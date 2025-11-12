"""
Backfill Script - Parse Existing Emails

This script processes existing emails in the email_archive table and populates
the current_message_text, current_message_html, has_quoted_content, and
extraction_confidence columns.

Usage:
    python3 backfill_existing_emails.py --database "postgresql://user:pass@host/db"

Optional arguments:
    --batch-size N     Process N emails at a time (default: 100)
    --limit N          Only process N emails total (for testing)
    --dry-run          Don't update database, just show what would be done
"""

import argparse
import sys
from email_parser import parse_email_content

try:
    import psycopg2
    from psycopg2.extras import RealDictCursor
except ImportError:
    print("ERROR: psycopg2 not installed. Install with: pip install psycopg2-binary")
    sys.exit(1)


def backfill_emails(connection_string, batch_size=100, limit=None, dry_run=False):
    """
    Backfill current_message fields for existing emails.

    Args:
        connection_string: PostgreSQL connection string
        batch_size: Number of emails to process per batch
        limit: Maximum number of emails to process (None = all)
        dry_run: If True, don't update database
    """
    print("=== EMAIL BACKFILL SCRIPT ===\n")
    print(f"Connection: {connection_string.split('@')[1] if '@' in connection_string else 'local'}")
    print(f"Batch size: {batch_size}")
    print(f"Limit: {limit if limit else 'None (process all)'}")
    print(f"Dry run: {dry_run}")
    print()

    # Connect to database
    try:
        conn = psycopg2.connect(connection_string)
        cur = conn.cursor(cursor_factory=RealDictCursor)
        print("✓ Connected to database\n")
    except Exception as e:
        print(f"✗ Failed to connect to database: {e}")
        sys.exit(1)

    # Count emails to process
    cur.execute("""
        SELECT COUNT(*)
        FROM email_archive
        WHERE current_message_text IS NULL
    """)
    total_to_process = cur.fetchone()['count']

    if limit:
        total_to_process = min(total_to_process, limit)

    print(f"Emails to process: {total_to_process:,}\n")

    if total_to_process == 0:
        print("No emails to process!")
        return

    # Process in batches
    processed = 0
    errors = 0
    stats = {
        'with_quotes': 0,
        'without_quotes': 0,
        'high_confidence': 0,
        'medium_confidence': 0,
        'low_confidence': 0
    }

    while processed < total_to_process:
        # Fetch batch
        batch_limit = min(batch_size, total_to_process - processed)

        cur.execute(f"""
            SELECT id, text_content, html_content, subject
            FROM email_archive
            WHERE current_message_text IS NULL
            ORDER BY date DESC
            LIMIT {batch_limit}
        """)

        batch = cur.fetchall()

        if not batch:
            break

        print(f"Processing batch: {processed + 1} to {processed + len(batch)} of {total_to_process}")

        # Process each email
        for email in batch:
            try:
                # Parse email
                result = parse_email_content(
                    text_content=email['text_content'],
                    html_content=email['html_content']
                )

                # Update statistics
                if result['has_quoted_content']:
                    stats['with_quotes'] += 1
                else:
                    stats['without_quotes'] += 1

                if result['confidence'] >= 0.8:
                    stats['high_confidence'] += 1
                elif result['confidence'] >= 0.6:
                    stats['medium_confidence'] += 1
                else:
                    stats['low_confidence'] += 1

                # Update database (unless dry run)
                if not dry_run:
                    cur.execute("""
                        UPDATE email_archive
                        SET
                            current_message_text = %s,
                            current_message_html = %s,
                            has_quoted_content = %s,
                            extraction_confidence = %s
                        WHERE id = %s
                    """, (
                        result['current_message_text'],
                        result['current_message_html'],
                        result['has_quoted_content'],
                        result['confidence'],
                        email['id']
                    ))

                processed += 1

                # Show progress for first 5 and every 10th email
                if processed <= 5 or processed % 10 == 0:
                    subject = email['subject'][:50] + '...' if len(email['subject']) > 50 else email['subject']
                    print(f"  {processed:>5}. {subject:<53} quotes={result['has_quoted_content']!s:<5} conf={result['confidence']:.2f}")

            except Exception as e:
                errors += 1
                print(f"  ERROR processing email {email['id']}: {e}")

        # Commit batch
        if not dry_run:
            conn.commit()
            print(f"✓ Batch committed\n")
        else:
            print(f"  (dry run - not committed)\n")

    # Final statistics
    print("\n" + "=" * 80)
    print("=== BACKFILL COMPLETE ===\n")
    print(f"Total processed: {processed:,}")
    print(f"Errors: {errors}")
    print()
    print("Statistics:")
    print(f"  Emails with quoted content: {stats['with_quotes']:,} ({stats['with_quotes']/processed*100:.1f}%)")
    print(f"  Emails without quotes: {stats['without_quotes']:,} ({stats['without_quotes']/processed*100:.1f}%)")
    print()
    print(f"  High confidence (≥0.8): {stats['high_confidence']:,} ({stats['high_confidence']/processed*100:.1f}%)")
    print(f"  Medium confidence (0.6-0.8): {stats['medium_confidence']:,} ({stats['medium_confidence']/processed*100:.1f}%)")
    print(f"  Low confidence (<0.6): {stats['low_confidence']:,} ({stats['low_confidence']/processed*100:.1f}%)")

    if dry_run:
        print("\n⚠ DRY RUN - No changes were made to the database")

    # Close connection
    cur.close()
    conn.close()


def main():
    parser = argparse.ArgumentParser(
        description='Backfill email_archive table with parsed current message content'
    )

    parser.add_argument(
        '--database',
        required=True,
        help='PostgreSQL connection string (e.g., postgresql://user:pass@localhost/dbname)'
    )

    parser.add_argument(
        '--batch-size',
        type=int,
        default=100,
        help='Number of emails to process per batch (default: 100)'
    )

    parser.add_argument(
        '--limit',
        type=int,
        help='Maximum number of emails to process (for testing)'
    )

    parser.add_argument(
        '--dry-run',
        action='store_true',
        help='Show what would be done without updating the database'
    )

    args = parser.parse_args()

    # Confirm before proceeding (unless dry run)
    if not args.dry_run:
        response = input("\nThis will update your email_archive table. Continue? (yes/no): ")
        if response.lower() != 'yes':
            print("Aborted.")
            sys.exit(0)

    backfill_emails(
        connection_string=args.database,
        batch_size=args.batch_size,
        limit=args.limit,
        dry_run=args.dry_run
    )


if __name__ == '__main__':
    main()
