# Email Thread Parser for GTD Workflow

## Overview

This solution addresses the problem of email thread noise in AI-based GTD (Getting Things Done) analysis. When emails contain quoted replies and thread history, AI models can get confused about what's current vs. historical, leading to incorrect recommendations.

## The Problem

Your sample data shows that **67% of emails contain quoted content from previous messages**, with some emails containing 95-99% quoted text. This creates several issues:

1. AI receives irrelevant historical information
2. GTD recommendations may be based on old thread content
3. Increased token usage and processing time
4. Reduced accuracy of next actions and waiting-for items

### Example

**Original Email (3,710 characters):**
```
Ok, I'll get with Ruben and line it up.

Grant

From: Brian Davila <bdavila@wadman.com>
Sent: Wednesday, November 12, 2025 1:55 PM
To: grant@concreteshopwest.com
Subject: Re: Delivery at 348 S Temple

Yes. Please let us know when you can make it out.

[... previous thread continues for 3,600+ more characters ...]
```

**Extracted Current Message (49 characters):**
```
Ok, I'll get with Ruben and line it up.

Grant
```

**98.7% reduction** - AI now receives only the relevant current message!

## Solution Architecture

The solution has three main components:

1. **Email Parser** - Python module that extracts current message content
2. **Database Schema Updates** - New columns to store extracted content
3. **n8n Workflow** - Automated GTD analysis using clean email content

## Performance Results

Based on your sample data:

- **Emails tested:** 15
- **Emails with quotes detected:** 10 (66.7%)
- **Average reduction for emails with quotes:** 95-99%
- **Overall content reduction:** 51.8%
- **Extraction confidence:** 90%+ for most emails

## Installation & Setup

### Step 1: Database Migration

Run the SQL migration to add new columns to your `email_archive` table:

```bash
psql -U your_username -d your_database -f migration_add_current_message_columns.sql
```

This adds:
- `current_message_text` - Extracted plain text
- `current_message_html` - Extracted HTML
- `has_quoted_content` - Boolean flag
- `extraction_confidence` - Confidence score (0-1)

### Step 2: Update Email Ingestion Workflow

#### Option A: Update Existing n8n Workflow

1. Open your email ingestion workflow in n8n
2. Add a new **Code** node after email retrieval
3. Copy the content from `n8n_email_parser_function.py` into the node
4. Update your database insert to include the new fields

#### Option B: Use Standalone Python Script

If your email ingestion is outside n8n:

```python
from email_parser import parse_email_content

# When saving email to database
result = parse_email_content(
    text_content=email_text,
    html_content=email_html
)

# Insert into database with additional fields
db.insert('email_archive', {
    'text_content': email_text,
    'html_content': email_html,
    'current_message_text': result['current_message_text'],
    'current_message_html': result['current_message_html'],
    'has_quoted_content': result['has_quoted_content'],
    'extraction_confidence': result['confidence']
})
```

### Step 3: Deploy GTD Workflow

1. Import `gtd_workflow_template.json` into n8n:
   - Open n8n
   - Click **Workflows** → **Import from File**
   - Select `gtd_workflow_template.json`

2. Configure credentials:
   - PostgreSQL connection
   - OpenAI API key

3. Update the webhook trigger URL in your Retool app

4. Copy the email parser code into the "Extract Current Email Message" node

### Step 4: Integrate with Retool

Add a button or automation in your Retool app that triggers when an email is assigned to a project:

```javascript
// In Retool button onClick
const response = await n8nWebhook.trigger({
  email_id: table1.selectedRow.data.id,
  project_id: projectSelector.value
});

// Display AI recommendations
if (response.data) {
  gtdResultsContainer.setValue(response.data);
}
```

## How It Works

### Email Parser Logic

The parser detects quoted content using multiple patterns:

**Strong Indicators (high confidence):**
- `From: ... Sent: ...` (Outlook-style headers)
- `On [date] ... wrote:` (Gmail-style)
- `----- Original Message -----`

**Weak Indicators (requires multiple matches):**
- Lines starting with `>`
- Email header patterns (Date:, To:, Subject:)
- Horizontal separators (`---`, `___`)

**HTML Parsing:**
- Removes `<blockquote>` tags
- Strips Gmail quote divs (`class="gmail_quote"`)
- Removes Outlook quote sections

### GTD Workflow

1. **Trigger:** Retool sends email_id and project_id
2. **Fetch Data:** Query email, next_actions, and waiting_for items
3. **Parse Email:** Extract current message only
4. **AI Analysis:** Send clean content to GPT-4 for GTD recommendations
5. **Process Results:**
   - Mark completed items as closed
   - Create new next actions
   - Create new waiting-for items
6. **Respond:** Return recommendations to Retool

### AI Prompt Structure

The AI receives:
```
=== EMAIL ===
Subject: [subject]
From: [sender]
Date: [date]

Content:
[CURRENT MESSAGE ONLY - no thread history]

=== EXISTING NEXT ACTIONS ===
[Open items for this project]

=== EXISTING WAITING FOR ITEMS ===
[Open waiting items for this project]
```

## Testing

### Test the Parser

```bash
# Run basic test
python3 email_parser.py

# Test on your CSV data
python3 test_parser_on_csv.py
```

### Test the n8n Workflow

1. Activate the workflow in n8n
2. Get the webhook URL
3. Test with curl:

```bash
curl -X POST https://your-n8n-instance.com/webhook/gtd-email-assignment \
  -H "Content-Type: application/json" \
  -d '{
    "email_id": 123,
    "project_id": 456
  }'
```

## Database Schema Reference

### email_archive Table (new columns)

| Column | Type | Description |
|--------|------|-------------|
| `current_message_text` | TEXT | Extracted current message (plain text) |
| `current_message_html` | TEXT | Extracted current message (HTML) |
| `has_quoted_content` | BOOLEAN | True if quotes were detected |
| `extraction_confidence` | DECIMAL(3,2) | Confidence score 0-1 |

### next_actions Table (expected structure)

| Column | Type | Description |
|--------|------|-------------|
| `id` | INTEGER | Primary key |
| `project_id` | INTEGER | Foreign key to projects |
| `description` | TEXT | Action description |
| `context` | VARCHAR | Context/category |
| `priority` | VARCHAR | high/medium/low |
| `closed` | BOOLEAN | Completion status |
| `closed_date` | TIMESTAMP | When closed |
| `closed_reason` | TEXT | Why closed |
| `source_email_id` | INTEGER | Reference to originating email |

### waiting_for Table (expected structure)

| Column | Type | Description |
|--------|------|-------------|
| `id` | INTEGER | Primary key |
| `project_id` | INTEGER | Foreign key to projects |
| `description` | TEXT | What we're waiting for |
| `waiting_for_person` | VARCHAR | Who we're waiting for |
| `reason` | TEXT | Why we're waiting |
| `closed` | BOOLEAN | Completion status |
| `closed_date` | TIMESTAMP | When closed |
| `closed_reason` | TEXT | Why closed |
| `source_email_id` | INTEGER | Reference to originating email |

## Backfilling Existing Emails

To parse existing emails in your database:

```python
import psycopg2
from email_parser import parse_email_content

conn = psycopg2.connect("your_connection_string")
cur = conn.cursor()

# Get emails without parsed content
cur.execute("""
    SELECT id, text_content, html_content
    FROM email_archive
    WHERE current_message_text IS NULL
""")

for email_id, text_content, html_content in cur.fetchall():
    result = parse_email_content(text_content, html_content)

    cur.execute("""
        UPDATE email_archive
        SET current_message_text = %s,
            current_message_html = %s,
            has_quoted_content = %s,
            extraction_confidence = %s
        WHERE id = %s
    """, (
        result['current_message_text'],
        result['current_message_html'],
        result['has_quoted_content'],
        result['confidence'],
        email_id
    ))

conn.commit()
```

## Monitoring & Maintenance

### Check Parser Performance

Query to see parser statistics:

```sql
SELECT
    has_quoted_content,
    COUNT(*) as email_count,
    AVG(extraction_confidence) as avg_confidence,
    AVG(LENGTH(text_content)) as avg_original_length,
    AVG(LENGTH(current_message_text)) as avg_extracted_length
FROM email_archive
WHERE current_message_text IS NOT NULL
GROUP BY has_quoted_content;
```

### Low Confidence Emails

Find emails where parser may need improvement:

```sql
SELECT id, subject, sender, extraction_confidence
FROM email_archive
WHERE extraction_confidence < 0.7
ORDER BY extraction_confidence ASC
LIMIT 20;
```

## Customization

### Adjust Quote Detection Patterns

Edit `email_parser.py` and modify the `QUOTE_PATTERNS` list to add patterns specific to your email environment:

```python
QUOTE_PATTERNS = [
    # Add your custom patterns
    (r'^Your\s+Company\s+wrote:', re.MULTILINE),
    # ... existing patterns
]
```

### Adjust AI Prompt

Edit the system message in `gtd_workflow_template.json` (AI Analysis node) to customize how GTD recommendations are made:

- Change prioritization logic
- Add specific context handling
- Modify output format

### Add Email Sender Context

Enhance AI decisions by including sender information:

```python
# In prepare-email-content node
item['json']['sender_context'] = f"Email from: {email.get('sender')}"
```

Then update the AI prompt to use this context.

## Troubleshooting

### Parser Not Detecting Quotes

**Symptom:** Emails with visible quoted content show `has_quoted_content = false`

**Solution:**
1. Check if your email format uses non-standard quote markers
2. Add custom patterns to `QUOTE_PATTERNS`
3. Lower the threshold in `parse_text_email()` (currently requires 2 quote indicators)

### Parser Removing Too Much Content

**Symptom:** Important new content is being cut off

**Solution:**
1. Check extraction_confidence - if low, this is a known issue
2. Look for false positive patterns in your emails
3. Adjust strong vs weak indicator balance

### AI Making Incorrect Recommendations

**Symptom:** AI suggests closing items that shouldn't be closed

**Solution:**
1. Verify the email content being sent (check `email_content_for_ai`)
2. Ensure parser is working correctly
3. Adjust AI temperature (lower = more conservative)
4. Enhance the system prompt with more specific instructions

### Database Performance Issues

**Symptom:** GTD workflow runs slowly

**Solution:**
1. Ensure indexes exist on `project_id` and `closed` columns
2. Add index: `CREATE INDEX idx_next_actions_project_closed ON next_actions(project_id, closed);`
3. Same for waiting_for table

## Files Reference

| File | Purpose |
|------|---------|
| `email_parser.py` | Core email parsing module |
| `test_parser_on_csv.py` | Test script for sample data |
| `n8n_email_parser_function.py` | n8n Code node implementation |
| `gtd_workflow_template.json` | Complete n8n GTD workflow |
| `migration_add_current_message_columns.sql` | Database schema update |
| `README.md` | This documentation |

## Next Steps

1. **Review your existing email ingestion workflow** - Share it so we can integrate the parser
2. **Run the database migration**
3. **Test the parser** on your data using `test_parser_on_csv.py`
4. **Import and configure** the GTD workflow in n8n
5. **Test end-to-end** with a sample email assignment
6. **Backfill existing emails** (optional)
7. **Monitor and adjust** based on results

## Support

For issues or questions:
1. Check the troubleshooting section above
2. Review test output from `test_parser_on_csv.py`
3. Examine low-confidence emails in your database
4. Adjust patterns and thresholds as needed

## License

This solution is provided as-is for your GTD email workflow implementation.
