# Retool Integration Guide

## Overview

This guide shows how to integrate the email parser and GTD workflow with your Retool inbox application.

## Architecture

```
Retool App → n8n Webhook → GTD Workflow → AI Analysis → Database Updates → Response to Retool
```

## Step 1: Setup n8n Webhook

1. Import `gtd_workflow_template.json` into n8n
2. Activate the workflow
3. Copy the webhook URL (something like: `https://your-n8n.com/webhook/gtd-email-assignment`)

## Step 2: Create Retool Resource

1. In Retool, go to **Resources** → **Create New**
2. Select **REST API**
3. Name it: `n8nGTDWorkflow`
4. Base URL: Your n8n webhook URL
5. Save

## Step 3: Add GTD Analysis Button to Your Inbox

### Add the Button

In your Retool inbox table, add a button column or action button:

```javascript
// Button Component Settings
Button text: "Run GTD Analysis"
Event handler: Query
```

### Create the Query

Create a new query named `runGTDAnalysis`:

```javascript
// Query type: REST API
// Resource: n8nGTDWorkflow

return await n8nGTDWorkflow.trigger({
  method: 'POST',
  headers: {
    'Content-Type': 'application/json'
  },
  body: JSON.stringify({
    email_id: {{ emailTable.selectedRow.data.id }},
    project_id: {{ emailTable.selectedRow.data.project_id }}
  })
});
```

### Display Results

Add a container to show GTD recommendations:

1. Add a **Container** component
2. Name it: `gtdResults`
3. Set visibility: `{{ runGTDAnalysis.data !== null }}`

Inside the container, add:

#### Summary Text
```javascript
// Text component
{{ runGTDAnalysis.data.summary }}
```

#### Completed Items Section
```javascript
// Text component - Header
**Items Marked Complete:**

// Table component
Data source: {{ runGTDAnalysis.data.completed_next_actions }}
Columns:
  - id
  - reason
```

#### New Next Actions Section
```javascript
// Text component - Header
**Suggested Next Actions:**

// Table component
Data source: {{ runGTDAnalysis.data.new_next_actions }}
Columns:
  - description
  - context
  - priority
```

#### New Waiting For Section
```javascript
// Text component - Header
**Suggested Waiting For Items:**

// Table component
Data source: {{ runGTDAnalysis.data.new_waiting_for }}
Columns:
  - description
  - waiting_for_person
  - reason
```

## Step 4: Auto-trigger on Project Assignment

To automatically run GTD analysis when an email is assigned to a project:

### Option A: Database Trigger (Recommended)

Create a PostgreSQL trigger:

```sql
CREATE OR REPLACE FUNCTION trigger_gtd_analysis()
RETURNS TRIGGER AS $$
BEGIN
  -- Only trigger if project_id changed from NULL to a value
  IF OLD.project_id IS NULL AND NEW.project_id IS NOT NULL THEN
    -- Call n8n webhook via pg_net or similar
    -- This requires pg_net extension or similar HTTP capability
    PERFORM net.http_post(
      url := 'https://your-n8n.com/webhook/gtd-email-assignment',
      headers := '{"Content-Type": "application/json"}'::jsonb,
      body := json_build_object(
        'email_id', NEW.id,
        'project_id', NEW.project_id
      )::jsonb
    );
  END IF;

  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER email_project_assignment_trigger
AFTER UPDATE OF project_id ON email_archive
FOR EACH ROW
EXECUTE FUNCTION trigger_gtd_analysis();
```

### Option B: Retool Workflow (Alternative)

If you can't use database triggers, create a Retool workflow:

1. **Trigger:** Database update on `email_archive` table
2. **Condition:** `{{ trigger.data.project_id !== null }}`
3. **Action:** Call n8n webhook with email_id and project_id

## Step 5: View Current Message Only

To show users the clean email content without thread noise:

### Add Toggle Button

```javascript
// Toggle component
Label: "Show Full Thread"
Default: false
```

### Modify Email Content Display

```javascript
// Text/HTML component showing email content

{{
  showFullThread.value
    ? emailTable.selectedRow.data.text_content
    : emailTable.selectedRow.data.current_message_text
}}
```

This lets users see the clean current message by default, with an option to view the full thread if needed.

## Step 6: Add Status Indicator

Show whether an email has been parsed:

```javascript
// Status badge component in table column

{{
  row.current_message_text !== null
    ? 'Parsed'
    : 'Not Parsed'
}}

// Style based on status
Color: {{ row.has_quoted_content ? 'blue' : 'gray' }}
```

## Example: Complete Button Handler

Here's a complete example of a sophisticated button handler that:
1. Runs GTD analysis
2. Shows loading state
3. Handles errors
4. Refreshes data

```javascript
// Button onClick handler

async function runGTDAnalysis() {
  try {
    // Show loading
    gtdLoadingSpinner.setHidden(false);

    // Get current email and project
    const email = emailTable.selectedRow.data;

    if (!email.project_id) {
      utils.showNotification({
        title: 'No Project Assigned',
        description: 'Please assign this email to a project first.',
        notificationType: 'warning'
      });
      return;
    }

    // Call n8n workflow
    const result = await n8nGTDWorkflow.trigger({
      method: 'POST',
      body: {
        email_id: email.id,
        project_id: email.project_id
      }
    });

    // Show success
    utils.showNotification({
      title: 'GTD Analysis Complete',
      description: result.data.summary,
      notificationType: 'success',
      duration: 5000
    });

    // Refresh tables
    nextActionsTable.trigger();
    waitingForTable.trigger();
    emailTable.trigger();

    // Show results container
    gtdResultsContainer.setHidden(false);

  } catch (error) {
    utils.showNotification({
      title: 'GTD Analysis Failed',
      description: error.message,
      notificationType: 'error'
    });
  } finally {
    gtdLoadingSpinner.setHidden(true);
  }
}

runGTDAnalysis();
```

## Monitoring & Debugging

### Check Parser Performance Query

Add a query to show parser statistics:

```sql
SELECT
  COUNT(*) as total_emails,
  COUNT(current_message_text) as parsed_emails,
  SUM(CASE WHEN has_quoted_content THEN 1 ELSE 0 END) as emails_with_quotes,
  AVG(extraction_confidence) as avg_confidence,
  AVG(LENGTH(text_content)) as avg_original_length,
  AVG(LENGTH(current_message_text)) as avg_parsed_length,
  ROUND(
    (1 - AVG(LENGTH(current_message_text)::float) / NULLIF(AVG(LENGTH(text_content)), 0)) * 100,
    1
  ) as avg_reduction_pct
FROM email_archive
WHERE current_message_text IS NOT NULL;
```

Display this in a stats card:

```javascript
// Stats component
Title: "Email Parser Performance"
Value: {{ parserStatsQuery.data[0].avg_reduction_pct + '%' }}
Label: "Average Content Reduction"
```

### Low Confidence Emails Query

Find emails where parser may need review:

```sql
SELECT
  id,
  subject,
  sender,
  date,
  extraction_confidence,
  has_quoted_content
FROM email_archive
WHERE extraction_confidence < 0.7
  AND current_message_text IS NOT NULL
ORDER BY extraction_confidence ASC
LIMIT 50;
```

## Advanced: Custom AI Instructions

Allow users to customize GTD recommendations by adding context:

### Add Text Input

```javascript
// Text Input component
Name: gtdInstructions
Label: "Additional Instructions for AI"
Placeholder: "e.g., Focus on urgent tasks, ignore FYI items"
```

### Modify n8n Workflow

Update the webhook to accept optional instructions:

```javascript
// In Retool query
body: {
  email_id: {{ emailTable.selectedRow.data.id }},
  project_id: {{ emailTable.selectedRow.data.project_id }},
  custom_instructions: {{ gtdInstructions.value }}
}
```

Then in n8n AI node, append to the prompt:

```
{{ $json.custom_instructions ? '\n\nAdditional Instructions: ' + $json.custom_instructions : '' }}
```

## Performance Tips

1. **Batch Processing:** If assigning multiple emails, collect them and send in one request
2. **Caching:** Cache n8n responses for 5 minutes to avoid re-running on repeated button clicks
3. **Async Processing:** Use Retool workflows for background processing if GTD analysis is slow
4. **Pagination:** Only show GTD button for emails assigned to projects (reduces unnecessary UI)

## Security Considerations

1. **Webhook Authentication:** Add a secret token to n8n webhook
2. **User Permissions:** Ensure users can only trigger GTD for emails they have access to
3. **Rate Limiting:** Add rate limiting in n8n to prevent abuse
4. **Data Validation:** Validate email_id and project_id in n8n before processing

### Example: Secure Webhook

In Retool, add header with secret:

```javascript
headers: {
  'Content-Type': 'application/json',
  'X-Webhook-Secret': '{{ retoolSecret }}'
}
```

In n8n, add an IF node after webhook:

```javascript
{{ $json.headers['x-webhook-secret'] === 'your-secret-token' }}
```

## Troubleshooting

### GTD Analysis Not Triggering

1. Check n8n workflow is active
2. Verify webhook URL is correct
3. Check Retool query logs for errors
4. Ensure email has project_id set

### Incorrect Recommendations

1. Verify email parser is extracting correctly (check `current_message_text`)
2. Review AI prompt in n8n workflow
3. Check if confidence score is low (< 0.7)
4. Adjust AI temperature setting

### Performance Issues

1. Add indexes on frequently queried columns
2. Use email_archive_current_messages view for queries
3. Implement caching for repeated analyses
4. Consider async processing for large batches

## Next Steps

1. ✓ Import GTD workflow into n8n
2. ✓ Configure database and API credentials
3. ✓ Add button to Retool inbox
4. ✓ Test with sample email
5. ✓ Add results display container
6. ✓ Set up auto-trigger (optional)
7. ✓ Monitor and adjust based on usage
