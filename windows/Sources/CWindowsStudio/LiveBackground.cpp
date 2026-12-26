#include "LiveBackground.h"
#define NOMINMAX
#include <windows.h>
#include <gdiplus.h>
#include <memory>
#include <vector>

namespace {
using namespace Gdiplus;

struct GraphicsRuntime {
    ULONG_PTR token = 0;
    Status status;
    GraphicsRuntime() {
        GdiplusStartupInput input;
        status = GdiplusStartup(&token, &input, nullptr);
    }
    ~GraphicsRuntime() { if (status == Ok) GdiplusShutdown(token); }
};

void rounded(GraphicsPath &shape, RectF box, REAL radius) {
    REAL d = radius * 2;
    shape.AddArc(box.X, box.Y, d, d, 180.f, 90.f);
    shape.AddArc(box.GetRight() - d, box.Y, d, d, 270.f, 90.f);
    shape.AddArc(box.GetRight() - d, box.GetBottom() - d, d, d, 0.f, 90.f);
    shape.AddArc(box.X, box.GetBottom() - d, d, d, 90.f, 90.f);
    shape.CloseFigure();
}

void light(Graphics &canvas, PointF center, REAL rx, REAL ry, Color color) {
    GraphicsPath shape;
    shape.AddEllipse(center.X - rx, center.Y - ry, rx * 2, ry * 2);
    PathGradientBrush glow(&shape);
    glow.SetCenterColor(color);
    glow.SetCenterPoint(center);
    INT count = 1;
    Color edge(0, color.GetR(), color.GetG(), color.GetB());
    glow.SetSurroundColors(&edge, &count);
    canvas.FillPath(&glow, &shape);
}

void label(Graphics &g, const WCHAR *value, REAL size, PointF origin, Color color, bool chinese = false) {
    FontFamily face(chinese ? L"Microsoft JhengHei" : L"Segoe UI");
    auto family = face.IsAvailable() ? &face : FontFamily::GenericSansSerif();
    Font font(family, size, FontStyleBold, UnitPixel);
    SolidBrush ink(color);
    g.DrawString(value, -1, &font, origin, StringFormat::GenericTypographic(), &ink);
}

void draw(Bitmap &image, REAL w, REAL h) {
    Graphics canvas(&image);
    canvas.SetSmoothingMode(SmoothingModeAntiAlias);
    canvas.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
    const REAL u = h / 1080.f, stage = w * .655f;
    LinearGradientBrush backdrop(RectF(0, 0, w, h), Color(0xff140f0c), Color(0xff2a1d15), LinearGradientModeVertical);
    canvas.FillRectangle(&backdrop, 0.f, 0.f, w, h);
    light(canvas, {stage * .5f, h * .42f}, stage * .62f, stage * .62f, Color(63, 242, 166, 90));
    light(canvas, {stage * .92f, h * .12f}, h * .55f, h * .55f, Color(26, 124, 140, 196));

    // Stable points of light: rebuilding the scene does not move them.
    uint64_t seed = 0xa12001;
    const auto random = [&seed]() {
        seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
        return static_cast<REAL>(seed >> 33) / 2147483648.f;
    };
    for (int i = 0; i < 26; ++i) {
        REAL x = stage * (.08f + random() * .86f), y = h * (.12f + random() * .55f);
        REAL radius = u * (8.f + 38.f * random());
        BYTE alpha = static_cast<BYTE>(7.f + 13.f * random());
        auto color = random() > .15f ? Color(alpha, 255, 196, 138) : Color(alpha, 185, 196, 240);
        light(canvas, {x, y}, radius, radius, color);
    }

    light(canvas, {stage * .5f, h * .91f}, stage * .46f, h * .11f, Color(54, 242, 176, 112));
    Pen line(Color(44, 242, 176, 112), 1.5f * u);
    canvas.DrawLine(&line, stage * .06f, h * .905f, stage * .94f, h * .905f);
    // Geometry matches the Core's chat text placement and wrapping calculations.
    RectF panel(w * .68f, h * .065f, w * .295f, h * .87f);
    GraphicsPath chat;
    rounded(chat, panel, 22 * u);
    SolidBrush panelFill(Color(158, 14, 10, 8)), red(Color(0xffe8574a)), white(Color(0xffffffff));
    canvas.FillPath(&panelFill, &chat);
    canvas.DrawPath(&line, &chat);
    canvas.DrawLine(&line, panel.X + 28 * u, panel.Y + 74 * u, panel.GetRight() - 28 * u, panel.Y + 74 * u);
    canvas.FillEllipse(&red, panel.X + 30 * u, panel.Y + 33 * u, 12 * u, 12 * u);
    if (panel.Width >= 300 * u) {
        label(canvas, L"\u804a\u5929\u5ba4", 26 * u, {panel.X + 52 * u, panel.Y + 20 * u}, Color(0xfff5e6d6), true);
        label(canvas, L"L I V E  C H A T", 15 * u, {panel.GetRight() - 144 * u, panel.Y + 28 * u}, Color(192, 242, 176, 112));
    } else {
        label(canvas, L"CHAT", 17 * u, {panel.X + 52 * u, panel.Y + 26 * u}, Color(0xfff5e6d6));
    }

    RectF tag(w * .03f, h * .058f, 74 * u, 30 * u);
    GraphicsPath badge;
    rounded(badge, tag, 15 * u);
    canvas.FillPath(&red, &badge);
    canvas.FillEllipse(&white, tag.X + 12 * u, tag.Y + 11 * u, 8 * u, 8 * u);
    label(canvas, L"LIVE", 15 * u, {tag.X + 26 * u, tag.Y + 4 * u}, Color(0xffffffff));
    label(canvas, L"A I   R O O M", 18 * u, {w * .03f, h * .95f}, Color(110, 245, 230, 214));
}

uint8_t *png(Bitmap &image, size_t &size) {
    UINT count = 0, length = 0;
    if (GetImageEncodersSize(&count, &length) != Ok || count == 0) return nullptr;
    std::vector<unsigned char> buffer(length);
    auto encoders = reinterpret_cast<ImageCodecInfo *>(buffer.data());
    if (GetImageEncoders(count, length, encoders) != Ok) return nullptr;
    const CLSID *encoder = nullptr;
    for (UINT i = 0; i < count; ++i)
        if (wcscmp(encoders[i].MimeType, L"image/png") == 0) encoder = &encoders[i].Clsid;
    if (!encoder) return nullptr;

    IStream *stream = nullptr;
    if (FAILED(CreateStreamOnHGlobal(nullptr, TRUE, &stream))) return nullptr;
    auto release = [](IStream *s) { s->Release(); };
    std::unique_ptr<IStream, decltype(release)> holder(stream, release);
    if (image.Save(stream, encoder, nullptr) != Ok) return nullptr;
    STATSTG info{};
    if (FAILED(stream->Stat(&info, STATFLAG_NONAME)) || info.cbSize.QuadPart == 0 || info.cbSize.QuadPart > 128ULL * 1024 * 1024)
        return nullptr;
    auto bytes = std::make_unique<uint8_t[]>(info.cbSize.LowPart);
    ULONG got = 0;
    if (FAILED(stream->Seek({}, STREAM_SEEK_SET, nullptr)) ||
        FAILED(stream->Read(bytes.get(), info.cbSize.LowPart, &got)) || got != info.cbSize.LowPart) return nullptr;
    size = got;
    return bytes.release();
}
}

uint8_t *ar_live_background(uint32_t width, uint32_t height, size_t *size) {
    *size = 0;
    if (width < 64 || height < 64 || width > 8192 || height > 8192 || width * height > 33554432) return nullptr;
    try {
        GraphicsRuntime runtime;
        if (runtime.status != Gdiplus::Ok) return nullptr;
        Gdiplus::Bitmap image(width, height, PixelFormat32bppPARGB);
        if (image.GetLastStatus() != Gdiplus::Ok) return nullptr;
        draw(image, static_cast<float>(width), static_cast<float>(height));
        return png(image, *size);
    } catch (...) { return nullptr; }
}

void ar_free_background(uint8_t *bytes) { delete[] bytes; }
