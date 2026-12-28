#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AIRPDFDocument AIRPDFDocument;
typedef enum {
    AIRPDFSuccess,
    AIRPDFUnreadable,
    AIRPDFLocked
} AIRPDFResult;

// All calls for a document are synchronous on the same worker thread.
// Open copies the input. Page indices are zero-based.
AIRPDFResult AIRPDFOpen(const uint8_t *bytes, size_t count, AIRPDFDocument **document, uint32_t *pages);
AIRPDFResult AIRPDFSelect(AIRPDFDocument *document, uint32_t index, double *width, double *height);
// Render the selected page. The returned bytes are borrowed until the next call or close.
AIRPDFResult AIRPDFRender(AIRPDFDocument *document, uint32_t width, uint32_t height,
                          const uint8_t **jpeg, size_t *count);
void AIRPDFClose(AIRPDFDocument *document);

#ifdef __cplusplus
}
#endif
