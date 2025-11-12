"""
Email Parser for GTD Workflow
Extracts current message content from email threads by removing quoted replies.

This module parses email text and HTML content to identify and extract only the
new content in reply emails, removing previous message quotes and thread history.
"""

import re
from typing import Tuple, Optional
from html.parser import HTMLParser
import html


class QuoteRemovingHTMLParser(HTMLParser):
    """HTML parser that removes blockquotes and common email quote structures."""

    def __init__(self):
        super().__init__()
        self.result = []
        self.in_blockquote = 0
        self.in_gmail_quote = False
        self.in_quoted_text = False

    def handle_starttag(self, tag, attrs):
        attrs_dict = dict(attrs)

        # Track blockquotes
        if tag == 'blockquote':
            self.in_blockquote += 1
            return

        # Gmail quote div
        if tag == 'div' and attrs_dict.get('class') == 'gmail_quote':
            self.in_gmail_quote = True
            return

        # Outlook quoted text
        if tag == 'div' and 'OutlookMessageHeader' in attrs_dict.get('class', ''):
            self.in_quoted_text = True
            return

        # Don't output tags if we're in a quoted section
        if not (self.in_blockquote or self.in_gmail_quote or self.in_quoted_text):
            self.result.append(self.get_starttag_text())

    def handle_endtag(self, tag):
        if tag == 'blockquote' and self.in_blockquote > 0:
            self.in_blockquote -= 1
            return

        if tag == 'div':
            if self.in_gmail_quote:
                self.in_gmail_quote = False
                return
            if self.in_quoted_text:
                self.in_quoted_text = False
                return

        if not (self.in_blockquote or self.in_gmail_quote or self.in_quoted_text):
            self.result.append(f'</{tag}>')

    def handle_data(self, data):
        if not (self.in_blockquote or self.in_gmail_quote or self.in_quoted_text):
            self.result.append(data)

    def get_result(self):
        return ''.join(self.result)


class EmailParser:
    """
    Parses email content to extract current message from threaded replies.
    """

    # Common patterns that indicate the start of quoted content
    QUOTE_PATTERNS = [
        # Outlook style
        (r'^[-_]{3,}\s*$', re.MULTILINE),  # Horizontal lines
        (r'^From:\s*.+$', re.MULTILINE),  # From: header
        (r'^Sent:\s*.+$', re.MULTILINE),  # Sent: header

        # Gmail/standard style
        (r'^On\s+.+\s+wrote:?\s*$', re.MULTILINE | re.IGNORECASE),
        (r'^On\s+\d{1,2}[/-]\d{1,2}[/-]\d{2,4}.+wrote:?\s*$', re.MULTILINE | re.IGNORECASE),

        # Forwarded messages
        (r'^[-]{5,}\s*Forwarded\s+[Mm]essage\s*[-]{5,}', re.MULTILINE),
        (r'^[-]{5,}\s*Original\s+[Mm]essage\s*[-]{5,}', re.MULTILINE),

        # Quote markers
        (r'^\s*>{1,}\s*.+$', re.MULTILINE),  # > quoted lines

        # Date/time headers (common in forwards)
        (r'^Date:\s*.+$', re.MULTILINE),
        (r'^To:\s*.+$', re.MULTILINE),
        (r'^Subject:\s*.+$', re.MULTILINE),
        (r'^Cc:\s*.+$', re.MULTILINE),
    ]

    # Patterns that are strong indicators of quote start
    STRONG_QUOTE_INDICATORS = [
        r'^From:\s*.+$',
        r'^On\s+.+\s+wrote:?\s*$',
        r'^[-]{5,}\s*Original\s+[Mm]essage\s*[-]{5,}',
    ]

    def __init__(self):
        """Initialize the email parser."""
        pass

    def parse_text_email(self, text_content: str) -> Tuple[str, bool]:
        """
        Extract current message from plain text email.

        Args:
            text_content: Full text content of the email

        Returns:
            Tuple of (extracted_current_message, has_quoted_content)
        """
        if not text_content or not text_content.strip():
            return "", False

        lines = text_content.split('\n')
        current_message_lines = []
        quote_start_index = None
        has_quoted_content = False

        # Look for the first strong indicator of quoted content
        for i, line in enumerate(lines):
            # Check strong indicators first
            for pattern_str in self.STRONG_QUOTE_INDICATORS:
                pattern = re.compile(pattern_str, re.MULTILINE | re.IGNORECASE)
                if pattern.match(line.strip()):
                    quote_start_index = i
                    has_quoted_content = True
                    break

            if quote_start_index is not None:
                break

        # If no strong indicator found, look for weaker patterns
        if quote_start_index is None:
            quote_line_count = 0
            consecutive_quotes = 0

            for i, line in enumerate(lines):
                stripped_line = line.strip()

                # Check if line starts with >
                if stripped_line.startswith('>'):
                    consecutive_quotes += 1
                    if consecutive_quotes >= 3:  # 3+ consecutive quoted lines
                        quote_start_index = i - 2
                        has_quoted_content = True
                        break
                else:
                    consecutive_quotes = 0

                # Check other patterns
                for pattern_str, flags in self.QUOTE_PATTERNS:
                    pattern = re.compile(pattern_str, flags)
                    if pattern.match(stripped_line):
                        quote_line_count += 1
                        # If we see multiple quote indicators close together
                        if quote_line_count >= 2 and i < len(lines) * 0.7:
                            quote_start_index = i
                            has_quoted_content = True
                            break

                if quote_start_index is not None:
                    break

        # Extract current message
        if quote_start_index is not None:
            current_message_lines = lines[:quote_start_index]
        else:
            current_message_lines = lines

        # Clean up the extracted message
        current_message = '\n'.join(current_message_lines).strip()

        # Remove trailing empty lines and whitespace
        while current_message.endswith('\n\n\n'):
            current_message = current_message.rstrip('\n') + '\n'

        return current_message, has_quoted_content

    def parse_html_email(self, html_content: str) -> Tuple[str, bool]:
        """
        Extract current message from HTML email.

        Args:
            html_content: Full HTML content of the email

        Returns:
            Tuple of (extracted_current_message, has_quoted_content)
        """
        if not html_content or not html_content.strip():
            return "", False

        # Check if there are blockquotes or gmail_quote divs
        has_quoted_content = (
            '<blockquote' in html_content.lower() or
            'gmail_quote' in html_content.lower() or
            'outlookmessageheader' in html_content.lower()
        )

        # Parse and remove quoted sections
        parser = QuoteRemovingHTMLParser()
        try:
            parser.feed(html_content)
            cleaned_html = parser.get_result()
        except Exception as e:
            # If parsing fails, return original content
            print(f"HTML parsing error: {e}")
            return html_content, False

        # Also check for text-based quote patterns in HTML
        # Convert HTML to text for pattern matching
        text_version = re.sub(r'<[^>]+>', '', cleaned_html)
        text_version = html.unescape(text_version)

        # Look for strong quote indicators in the text
        for pattern_str in self.STRONG_QUOTE_INDICATORS:
            pattern = re.compile(pattern_str, re.MULTILINE | re.IGNORECASE)
            match = pattern.search(text_version)
            if match:
                # Find this position in the HTML and truncate
                # This is a simplified approach - for more accuracy,
                # we'd need to track positions through HTML parsing
                has_quoted_content = True
                break

        return cleaned_html.strip(), has_quoted_content

    def parse_email(self, text_content: Optional[str] = None,
                    html_content: Optional[str] = None) -> dict:
        """
        Parse email and extract current message from both text and HTML.

        Args:
            text_content: Plain text email content
            html_content: HTML email content

        Returns:
            Dictionary with keys:
            - current_message_text: Extracted text content
            - current_message_html: Extracted HTML content
            - has_quoted_content: Boolean indicating if quotes were found
            - confidence: Confidence score (0-1) in the extraction
        """
        result = {
            'current_message_text': '',
            'current_message_html': '',
            'has_quoted_content': False,
            'confidence': 1.0
        }

        text_has_quotes = False
        html_has_quotes = False

        # Parse text content
        if text_content:
            current_text, text_has_quotes = self.parse_text_email(text_content)
            result['current_message_text'] = current_text

        # Parse HTML content
        if html_content:
            current_html, html_has_quotes = self.parse_html_email(html_content)
            result['current_message_html'] = current_html

        # Determine if quoted content was found
        result['has_quoted_content'] = text_has_quotes or html_has_quotes

        # Calculate confidence based on consistency
        if text_content and html_content:
            # Both formats available - check consistency
            if text_has_quotes == html_has_quotes:
                result['confidence'] = 0.9
            else:
                result['confidence'] = 0.7
        elif text_content or html_content:
            # Only one format - moderate confidence
            result['confidence'] = 0.8
        else:
            # No content
            result['confidence'] = 0.0

        return result


def parse_email_content(text_content: Optional[str] = None,
                       html_content: Optional[str] = None) -> dict:
    """
    Convenience function to parse email content.

    Args:
        text_content: Plain text email content
        html_content: HTML email content

    Returns:
        Dictionary with parsed email data
    """
    parser = EmailParser()
    return parser.parse_email(text_content, html_content)


# Example usage for testing
if __name__ == "__main__":
    # Test with sample email
    sample_text = """Ok, I'll get with Ruben and line it up.

Grant

From: Brian Davila <bdavila@wadman.com>
Sent: Wednesday, November 12, 2025 1:55 PM
To: grant@concreteshopwest.com
Subject: Re: Delivery at 348 S Temple

Yes. Please let us know when you can make it out.

Thanks

On Wed, Nov 12, 2025 at 11:52 AM <grant@concreteshopwest.com> wrote:
> Hi Brian, do you know if we received permission?
"""

    result = parse_email_content(text_content=sample_text)

    print("=== EMAIL PARSER TEST ===")
    print(f"\nOriginal length: {len(sample_text)}")
    print(f"Extracted length: {len(result['current_message_text'])}")
    print(f"Has quoted content: {result['has_quoted_content']}")
    print(f"Confidence: {result['confidence']}")
    print(f"\nExtracted message:\n{result['current_message_text']}")
