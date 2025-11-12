"""
Test the email parser on the sample CSV data.
"""

import csv
import sys
from email_parser import parse_email_content

# Increase CSV field size limit for large email content
csv.field_size_limit(sys.maxsize)

def test_parser():
    """Test the parser on actual email data from CSV."""

    print("=== TESTING EMAIL PARSER ON SAMPLE DATA ===\n")

    with open('email_archive sample.csv', 'r', encoding='utf-8') as f:
        reader = csv.DictReader(f)

        emails_tested = 0
        emails_with_quotes = 0
        total_original_length = 0
        total_extracted_length = 0

        print(f"{'Email #':<8} {'Has Quotes':<12} {'Original':<12} {'Extracted':<12} {'Reduction':<10}")
        print("-" * 64)

        for i, row in enumerate(reader, 1):
            text_content = row.get('text_content', '')
            html_content = row.get('html_content', '')

            if not text_content and not html_content:
                continue

            # Parse the email
            result = parse_email_content(
                text_content=text_content if text_content else None,
                html_content=html_content if html_content else None
            )

            emails_tested += 1

            orig_len = len(text_content) if text_content else len(html_content)
            extr_len = len(result['current_message_text']) if result['current_message_text'] else len(result['current_message_html'])

            reduction = 0
            if orig_len > 0:
                reduction = ((orig_len - extr_len) / orig_len) * 100

            total_original_length += orig_len
            total_extracted_length += extr_len

            if result['has_quoted_content']:
                emails_with_quotes += 1

            print(f"{i:<8} {str(result['has_quoted_content']):<12} {orig_len:<12} {extr_len:<12} {reduction:>6.1f}%")

            # Show details for first 3 emails with quotes
            if result['has_quoted_content'] and emails_with_quotes <= 3:
                print(f"\n  Subject: {row.get('subject', 'N/A')[:70]}")
                print(f"  Date: {row.get('date', 'N/A')}")
                print(f"  In-Reply-To: {row.get('in_reply_to', 'N/A')[:50]}")
                print(f"  Confidence: {result['confidence']}")
                print(f"\n  Original first 200 chars:")
                print(f"  {text_content[:200]}")
                print(f"\n  Extracted message:")
                print(f"  {result['current_message_text'][:300]}")
                print("\n" + "=" * 80 + "\n")

    print(f"\n=== SUMMARY ===")
    print(f"Emails tested: {emails_tested}")
    print(f"Emails with quoted content detected: {emails_with_quotes} ({emails_with_quotes/emails_tested*100:.1f}%)")
    print(f"Total original content: {total_original_length:,} characters")
    print(f"Total extracted content: {total_extracted_length:,} characters")
    print(f"Overall reduction: {(total_original_length - total_extracted_length) / total_original_length * 100:.1f}%")


if __name__ == "__main__":
    test_parser()
