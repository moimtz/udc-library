"""Tasks of the AI service, one folder each (see udc_ai/service/registry.py).

  udc_classify   reads a PDF (text, OCR if scanned), finds its bibliographic data and proposes UDC numbers;
                 learns from the numbers people save.
  metadata       helpers used by udc_classify: catalog lookups (enrich), checks (verify), optional LLM (llm).
                 Not a task of its own (no task.py), so it is not listed below.
"""

# tasks the service offers (folders with a task.py)
ENABLED = ["udc_classify"]
