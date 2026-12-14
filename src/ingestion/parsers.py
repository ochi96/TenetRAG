from __future__ import annotations

import re
from html.parser import HTMLParser
from pathlib import Path

from src.ingestion.models import DocType, ParsedDocument, SectionNode

_ATX_HEADING_RE = re.compile(r"^(#{1,6})\s+(.+?)\s*#*\s*$")


def _update_breadcrumb_stack(
    stack: list[tuple[int, str]], level: int, title: str
) -> list[str]:
    """Maintain a hierarchical heading stack where deeper levels nest under shallower ones."""
    while stack and stack[-1][0] >= level:
        stack.pop()
    cleaned_title = title.strip()
    stack.append((level, cleaned_title))
    return [item_title for _, item_title in stack]


def parse_markdown(
    *,
    tenant_id: str,
    source_uri: str,
    raw_text: str,
    allowed_roles: list[str],
    title: str | None = None,
) -> ParsedDocument:
    """Parse Markdown into heading-aware sections preserving ancestor breadcrumbs."""
    lines = raw_text.replace("\r\n", "\n").splitlines()
    stack: list[tuple[int, str]] = []
    sections: list[SectionNode] = []

    current_title = title or Path(source_uri).stem or "Untitled"
    current_breadcrumb: list[str] = [current_title]
    current_level = 1
    buffer: list[str] = []
    in_code_fence = False

    def flush_section() -> None:
        body = "\n".join(buffer).strip()
        if body:
            sections.append(
                SectionNode(
                    title=current_title,
                    breadcrumb=list(current_breadcrumb),
                    level=current_level,
                    content=body,
                )
            )
        buffer.clear()

    seen_heading = False
    for line in lines:
        stripped = line.lstrip()
        if stripped.startswith("```") or stripped.startswith("~~~"):
            in_code_fence = not in_code_fence
            buffer.append(line)
            continue

        if not in_code_fence:
            match = _ATX_HEADING_RE.match(line)
            if match:
                flush_section()
                level = len(match.group(1))
                heading_text = match.group(2).strip()
                if not seen_heading and title is None and level == 1:
                    current_title = heading_text
                else:
                    current_title = heading_text
                current_level = level
                current_breadcrumb = _update_breadcrumb_stack(stack, level, heading_text)
                seen_heading = True
                continue

        buffer.append(line)

    flush_section()

    if not sections and raw_text.strip():
        sections.append(
            SectionNode(
                title=current_title,
                breadcrumb=[current_title],
                level=1,
                content=raw_text.strip(),
            )
        )

    return ParsedDocument(
        tenant_id=tenant_id,
        source_uri=source_uri,
        title=current_title,
        doc_type=DocType.MARKDOWN,
        allowed_roles=allowed_roles,
        sections=sections,
        raw_text=raw_text,
    )


class _SectionHTMLParser(HTMLParser):
    """Lightweight HTML parser that tracks h1-h6 breadcrumbs and block content."""

    _HEADING_TAGS = {"h1": 1, "h2": 2, "h3": 3, "h4": 4, "h5": 5, "h6": 6}
    _BLOCK_TAGS = {"p", "pre", "code", "li", "td", "th", "blockquote"}
    _SKIP_TAGS = {"script", "style", "nav", "footer"}

    def __init__(self, root_title: str) -> None:
        super().__init__(convert_charrefs=True)
        self.root_title = root_title
        self.stack: list[tuple[int, str]] = []
        self.sections: list[SectionNode] = []
        self.doc_title: str | None = None

        self._in_title = False
        self._skip_depth = 0
        self._active_heading_level: int | None = None
        self._heading_buf: list[str] = []

        self.current_title = root_title
        self.current_level = 1
        self.current_breadcrumb: list[str] = [root_title]
        self._body_buf: list[str] = []

    def _flush_body(self) -> None:
        text = re.sub(r"\n{3,}", "\n\n", "".join(self._body_buf)).strip()
        if text:
            self.sections.append(
                SectionNode(
                    title=self.current_title,
                    breadcrumb=list(self.current_breadcrumb),
                    level=self.current_level,
                    content=text,
                )
            )
        self._body_buf.clear()

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        t = tag.lower()
        if t in self._SKIP_TAGS:
            self._skip_depth += 1
            return
        if self._skip_depth > 0:
            return

        if t == "title":
            self._in_title = True
            return

        if t in self._HEADING_TAGS:
            self._flush_body()
            self._active_heading_level = self._HEADING_TAGS[t]
            self._heading_buf.clear()
            return

        if t == "li":
            self._body_buf.append("\n- ")
        elif t in self._BLOCK_TAGS:
            self._body_buf.append("\n")

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in self._SKIP_TAGS and self._skip_depth > 0:
            self._skip_depth -= 1
            return
        if self._skip_depth > 0:
            return

        if t == "title":
            self._in_title = False
            return

        if t in self._HEADING_TAGS and self._active_heading_level is not None:
            heading_text = re.sub(r"\s+", " ", "".join(self._heading_buf)).strip()
            if heading_text:
                if self.doc_title is None and self._active_heading_level == 1:
                    self.doc_title = heading_text
                self.current_title = heading_text
                self.current_level = self._active_heading_level
                self.current_breadcrumb = _update_breadcrumb_stack(
                    self.stack, self._active_heading_level, heading_text
                )
            self._active_heading_level = None
            self._heading_buf.clear()
            return

        if t in self._BLOCK_TAGS:
            self._body_buf.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth > 0:
            return
        if self._in_title:
            cleaned = data.strip()
            if cleaned and not self.doc_title:
                self.doc_title = cleaned
            return
        if self._active_heading_level is not None:
            self._heading_buf.append(data)
        else:
            self._body_buf.append(data)

    def finalize(self) -> list[SectionNode]:
        self._flush_body()
        return self.sections


def parse_html(
    *,
    tenant_id: str,
    source_uri: str,
    raw_html: str,
    allowed_roles: list[str],
    title: str | None = None,
) -> ParsedDocument:
    """Parse HTML into sections with hierarchical heading breadcrumbs."""
    fallback_title = title or Path(source_uri).stem or "Untitled"
    parser = _SectionHTMLParser(root_title=fallback_title)
    parser.feed(raw_html)
    parser.close()
    sections = parser.finalize()
    resolved_title = title or parser.doc_title or fallback_title

    if not sections:
        plain = re.sub(r"\s+", " ", raw_html).strip() or fallback_title
        sections = [
            SectionNode(
                title=resolved_title,
                breadcrumb=[resolved_title],
                level=1,
                content=plain,
            )
        ]

    return ParsedDocument(
        tenant_id=tenant_id,
        source_uri=source_uri,
        title=resolved_title,
        doc_type=DocType.HTML,
        allowed_roles=allowed_roles,
        sections=sections,
        raw_text=raw_html,
    )


def parse_pdf_bytes(
    *,
    tenant_id: str,
    source_uri: str,
    pdf_bytes: bytes,
    allowed_roles: list[str],
    title: str | None = None,
) -> ParsedDocument:
    """Extract per-page sections from PDF bytes when `pypdf` is installed."""
    try:
        from io import BytesIO
        from pypdf import PdfReader  # type: ignore[import-not-found]
    except ImportError as exc:
        raise RuntimeError(
            "PDF parsing requires `pypdf`. Install it with `uv add pypdf` or `pip install pypdf`."
        ) from exc

    resolved_title = title or Path(source_uri).stem or "Untitled PDF"
    reader = PdfReader(BytesIO(pdf_bytes))
    sections: list[SectionNode] = []
    all_text_parts: list[str] = []

    for idx, page in enumerate(reader.pages, start=1):
        extracted = (page.extract_text() or "").strip()
        if not extracted:
            continue
        all_text_parts.append(extracted)
        page_label = f"Page {idx}"
        sections.append(
            SectionNode(
                title=page_label,
                breadcrumb=[resolved_title, page_label],
                level=2,
                content=extracted,
                metadata={"page_number": idx},
            )
        )

    joined_text = "\n\n".join(all_text_parts).strip()
    if not joined_text:
        raise ValueError(f"No extractable text found in PDF: {source_uri}")

    return ParsedDocument(
        tenant_id=tenant_id,
        source_uri=source_uri,
        title=resolved_title,
        doc_type=DocType.PDF,
        allowed_roles=allowed_roles,
        sections=sections,
        raw_text=joined_text,
    )