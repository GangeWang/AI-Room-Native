#include "CWindowsPDF.h"
#include <memory>
#include <vector>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Data.Pdf.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.UI.h>

using namespace winrt::Windows::Data::Pdf;
using namespace winrt::Windows::Storage::Streams;

// The caller is the Codex worker, never the UI thread. Balance every successful
// apartment entry, including one made on an already initialized thread.
struct PDFWorker {
    PDFWorker() { winrt::init_apartment(winrt::apartment_type::multi_threaded); }
    ~PDFWorker() { winrt::uninit_apartment(); }
};

struct AIRPDFDocument {
    PDFWorker worker;  // Release the document and its stream before leaving WinRT.
    InMemoryRandomAccessStream source;
    PdfDocument pdf{nullptr};
    PdfPage page{nullptr};
    std::vector<uint8_t> image;
};

AIRPDFResult AIRPDFOpen(const uint8_t *bytes, size_t count, AIRPDFDocument **document, uint32_t *pages) {
    if (!bytes || !count || count > UINT32_MAX || !document || !pages) return AIRPDFUnreadable;
    try {
        auto owned = std::make_unique<AIRPDFDocument>();
        auto &stream = owned->source;
        DataWriter writer(stream.GetOutputStreamAt(0));
        writer.WriteBytes(winrt::array_view<const uint8_t>(bytes, bytes + count));
        if (writer.StoreAsync().get() != count) return AIRPDFUnreadable;
        writer.DetachStream();
        stream.Seek(0);
        owned->pdf = PdfDocument::LoadFromStreamAsync(stream).get();
        if (owned->pdf.IsPasswordProtected()) return AIRPDFLocked;
        *pages = owned->pdf.PageCount();
        *document = owned.release();
        return AIRPDFSuccess;
    } catch (winrt::hresult_error const &error) {
        // HRESULT_FROM_WIN32(ERROR_WRONG_PASSWORD)
        return static_cast<uint32_t>(error.code().value) == 0x8007052B ? AIRPDFLocked : AIRPDFUnreadable;
    } catch (...) { return AIRPDFUnreadable; }
}

AIRPDFResult AIRPDFSelect(AIRPDFDocument *document, uint32_t index, double *width, double *height) {
    if (!document || !width || !height) return AIRPDFUnreadable;
    try {
        if (document->page) document->page.Close();
        document->page = document->pdf.GetPage(index);
        auto size = document->page.Size();
        *width = size.Width;
        *height = size.Height;
        return AIRPDFSuccess;
    } catch (...) { return AIRPDFUnreadable; }
}

AIRPDFResult AIRPDFRender(AIRPDFDocument *document, uint32_t width, uint32_t height,
                          const uint8_t **jpeg, size_t *count) {
    if (!document || !document->page || !width || !height || !jpeg || !count) return AIRPDFUnreadable;
    try {
        InMemoryRandomAccessStream stream;
        PdfPageRenderOptions options;
        options.BitmapEncoderId(winrt::Windows::Graphics::Imaging::BitmapEncoder::JpegEncoderId());
        options.BackgroundColor({255, 255, 255, 255});
        options.DestinationWidth(width);
        options.DestinationHeight(height);
        document->page.RenderToStreamAsync(stream, options).get();
        auto size = stream.Size();
        if (!size || size > UINT32_MAX) return AIRPDFUnreadable;
        DataReader reader(stream.GetInputStreamAt(0));
        if (reader.LoadAsync(static_cast<uint32_t>(size)).get() != size) return AIRPDFUnreadable;
        document->image.resize(size);
        reader.ReadBytes(document->image);
        *jpeg = document->image.data();
        *count = document->image.size();
        return AIRPDFSuccess;
    } catch (...) { return AIRPDFUnreadable; }
}

void AIRPDFClose(AIRPDFDocument *document) { delete document; }
