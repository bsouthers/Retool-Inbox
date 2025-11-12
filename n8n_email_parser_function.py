"""
N8N Function Node: Email Parser Integration

This code is designed to be used in an n8n "Code" node (Python)
within your email ingestion workflow.

SETUP INSTRUCTIONS:
1. In your n8n workflow, add a "Code" node after email retrieval
2. Set the language to "Python"
3. Copy this code into the node
4. The node will receive email data from the previous node
5. It will output the parsed email with current_message fields added

INPUT: Email item with fields: text_content, html_content
OUTPUT: Same item with added fields:
  - current_message_text
  - current_message_html
  - has_quoted_content
  - extraction_confidence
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

        if tag == 'blockquote':
            self.in_blockquote += 1
            return

        if tag == 'div' and attrs_dict.get('class') == 'gmail_quote':
            self.in_gmail_quote = True
            return

        if tag == 'div' and 'OutlookMessageHeader' in attrs_dict.get('class', ''):
            self.in_quoted_text = True
            return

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
    """Parses email content to extract current message from threaded replies."""

    STRONG_QUOTE_INDICATORS = [
        r'^From:\s*.+$',
        r'^On\s+.+\s+wrote:?\s*$',
        r'^[-]{5,}\s*Original\s+[Mm]essage\s*[-]{5,}',
    ]

    QUOTE_PATTERNS = [
        (r'^[-_]{3,}\s*$', re.MULTILINE),
        (r'^From:\s*.+$', re.MULTILINE),
        (r'^Sent:\s*.+$', re.MULTILINE),
        (r'^On\s+.+\s+wrote:?\s*$', re.MULTILINE | re.IGNORECASE),
        (r'^On\s+\d{1,2}[/-]\d{1,2}[/-]\d{2,4}.+wrote:?\s*$', re.MULTILINE | re.IGNORECASE),
        (r'^[-]{5,}\s*Forwarded\s+[Mm]essage\s*[-]{5,}', re.MULTILINE),
        (r'^[-]{5,}\s*Original\s+[Mm]essage\s*[-]{5,}', re.MULTILINE),
        (r'^\s*>{1,}\s*.+$', re.MULTILINE),
        (r'^Date:\s*.+$', re.MULTILINE),
        (r'^To:\s*.+$', re.MULTILINE),
        (r'^Subject:\s*.+$', re.MULTILINE),
        (r'^Cc:\s*.+$', re.MULTILINE),
    ]

    def parse_text_email(self, text_content: str) -> Tuple[str, bool]:
        """Extract current message from plain text email."""
        if not text_content or not text_content.strip():
            return "", False

        lines = text_content.split('\n')
        quote_start_index = None
        has_quoted_content = False

        # Look for strong indicators
        for i, line in enumerate(lines):
            for pattern_str in self.STRONG_QUOTE_INDICATORS:
                pattern = re.compile(pattern_str, re.MULTILINE | re.IGNORECASE)
                if pattern.match(line.strip()):
                    quote_start_index = i
                    has_quoted_content = True
                    break
            if quote_start_index is not None:
                break

        # Look for weaker patterns if needed
        if quote_start_index is None:
            consecutive_quotes = 0
            quote_line_count = 0

            for i, line in enumerate(lines):
                stripped_line = line.strip()

                if stripped_line.startswith('>'):
                    consecutive_quotes += 1
                    if consecutive_quotes >= 3:
                        quote_start_index = i - 2
                        has_quoted_content = True
                        break
                else:
                    consecutive_quotes = 0

                for pattern_str, flags in self.QUOTE_PATTERNS:
                    pattern = re.compile(pattern_str, flags)
                    if pattern.match(stripped_line):
                        quote_line_count += 1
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

        current_message = '\n'.join(current_message_lines).strip()

        return current_message, has_quoted_content

    def parse_html_email(self, html_content: str) -> Tuple[str, bool]:
        """Extract current message from HTML email."""
        if not html_content or not html_content.strip():
            return "", False

        has_quoted_content = (
            '<blockquote' in html_content.lower() or
            'gmail_quote' in html_content.lower() or
            'outlookmessageheader' in html_content.lower()
        )

        parser = QuoteRemovingHTMLParser()
        try:
            parser.feed(html_content)
            cleaned_html = parser.get_result()
        except Exception as e:
            return html_content, False

        return cleaned_html.strip(), has_quoted_content

    def parse_email(self, text_content: Optional[str] = None,
                    html_content: Optional[str] = None) -> dict:
        """Parse email and extract current message from both text and HTML."""
        result = {
            'current_message_text': '',
            'current_message_html': '',
            'has_quoted_content': False,
            'confidence': 1.0
        }

        text_has_quotes = False
        html_has_quotes = False

        if text_content:
            current_text, text_has_quotes = self.parse_text_email(text_content)
            result['current_message_text'] = current_text

        if html_content:
            current_html, html_has_quotes = self.parse_html_email(html_content)
            result['current_message_html'] = current_html

        result['has_quoted_content'] = text_has_quotes or html_has_quotes

        if text_content and html_content:
            if text_has_quotes == html_has_quotes:
                result['confidence'] = 0.9
            else:
                result['confidence'] = 0.7
        elif text_content or html_content:
            result['confidence'] = 0.8
        else:
            result['confidence'] = 0.0

        return result


# ============================================================================
# N8N EXECUTION CODE
# This is the code that will run in your n8n Code node
# ============================================================================

# Initialize parser
parser = EmailParser()

# Process each email item from the input
for item in items:
    # Get email content from the input item
    text_content = item.get('json', {}).get('text_content')
    html_content = item.get('json', {}).get('html_content')

    # Parse the email
    parsed = parser.parse_email(
        text_content=text_content,
        html_content=html_content
    )

    # Add the parsed fields to the item
    item['json']['current_message_text'] = parsed['current_message_text']
    item['json']['current_message_html'] = parsed['current_message_html']
    item['json']['has_quoted_content'] = parsed['has_quoted_content']
    item['json']['extraction_confidence'] = parsed['confidence']

# Return the modified items
return items
