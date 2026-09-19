"""Shared constants for the library indexer package.

Timeouts and the spawn multiprocessing context, scoped to what the book
library needs (PDFs only — no comic-archive/audio support).
"""
import multiprocessing

_FITZ_TIMEOUT = 30
_DB_TIMEOUT = 30

_EXTRACT_TIMEOUT = 1800

_OCR_PAGE_TIMEOUT = 120

_THUMBNAIL_TIMEOUT = 30

_MP_CONTEXT = multiprocessing.get_context("spawn")
