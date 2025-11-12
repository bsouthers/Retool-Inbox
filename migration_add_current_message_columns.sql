-- Migration: Add current message extraction columns to email_archive table
-- Purpose: Store extracted current message content separate from full threaded emails
-- Created: 2025-11-12

-- Add new columns for current message content
ALTER TABLE email_archive
ADD COLUMN IF NOT EXISTS current_message_text TEXT,
ADD COLUMN IF NOT EXISTS current_message_html TEXT,
ADD COLUMN IF NOT EXISTS has_quoted_content BOOLEAN DEFAULT FALSE,
ADD COLUMN IF NOT EXISTS extraction_confidence DECIMAL(3,2);

-- Add comment to document the purpose of these columns
COMMENT ON COLUMN email_archive.current_message_text IS 'Extracted current message from text_content, with quoted replies removed';
COMMENT ON COLUMN email_archive.current_message_html IS 'Extracted current message from html_content, with quoted replies removed';
COMMENT ON COLUMN email_archive.has_quoted_content IS 'Indicates whether the email contained quoted/threaded content';
COMMENT ON COLUMN email_archive.extraction_confidence IS 'Confidence score (0-1) of the extraction accuracy';

-- Create an index on has_quoted_content for efficient querying
CREATE INDEX IF NOT EXISTS idx_email_archive_has_quoted_content
ON email_archive(has_quoted_content);

-- Create an index on project_id for the GTD workflow queries
-- (if it doesn't already exist)
CREATE INDEX IF NOT EXISTS idx_email_archive_project_id
ON email_archive(project_id) WHERE project_id IS NOT NULL;

-- Optional: Create a view for easy querying of current messages
CREATE OR REPLACE VIEW email_archive_current_messages AS
SELECT
    id,
    date,
    thread_id,
    subject,
    sender,
    recipient,
    project_id,
    -- Use current_message if available, otherwise fall back to original content
    COALESCE(current_message_text, text_content) AS message_text,
    COALESCE(current_message_html, html_content) AS message_html,
    has_quoted_content,
    extraction_confidence,
    created_by_user_id,
    modified_by_user_id
FROM email_archive;

COMMENT ON VIEW email_archive_current_messages IS 'View that shows current message content, falling back to original content if extraction not performed';

-- Grant appropriate permissions (adjust role names as needed for your setup)
-- GRANT SELECT ON email_archive_current_messages TO your_app_role;
