// Swift does not import the shell's COM interfaces. Compiles to nothing on other systems.
#ifdef _WIN32
#define COBJMACROS
#define CINTERFACE
#include "CWindowsTrash.h"
#include <windows.h>
#include <shlobj.h>
#include <shobjidl.h>

typedef struct {
    IFileOperationProgressSink base;
    wchar_t *destination;
    size_t capacity;
    HRESULT result;
} Sink;

// The sink lives on the stack for one operation, so it is not counted.
static HRESULT STDMETHODCALLTYPE query(IFileOperationProgressSink *self, REFIID id, void **out) {
    if (IsEqualIID(id, &IID_IUnknown) || IsEqualIID(id, &IID_IFileOperationProgressSink)) { *out = self; return S_OK; }
    *out = NULL;
    return E_NOINTERFACE;
}
static ULONG STDMETHODCALLTYPE count(IFileOperationProgressSink *self) { (void)self; return 1; }
static HRESULT STDMETHODCALLTYPE simple(IFileOperationProgressSink *self) { (void)self; return S_OK; }
static HRESULT STDMETHODCALLTYPE finish(IFileOperationProgressSink *self, HRESULT code) { (void)self; (void)code; return S_OK; }
static HRESULT STDMETHODCALLTYPE preRename(IFileOperationProgressSink *s, DWORD f, IShellItem *i, LPCWSTR n) { (void)s; (void)f; (void)i; (void)n; return S_OK; }
static HRESULT STDMETHODCALLTYPE postRename(IFileOperationProgressSink *s, DWORD f, IShellItem *i, LPCWSTR n, HRESULT r, IShellItem *c) { (void)s; (void)f; (void)i; (void)n; (void)r; (void)c; return S_OK; }
static HRESULT STDMETHODCALLTYPE preMove(IFileOperationProgressSink *s, DWORD f, IShellItem *i, IShellItem *d, LPCWSTR n) { (void)s; (void)f; (void)i; (void)d; (void)n; return S_OK; }
static HRESULT STDMETHODCALLTYPE postMove(IFileOperationProgressSink *s, DWORD f, IShellItem *i, IShellItem *d, LPCWSTR n, HRESULT r, IShellItem *c) { (void)s; (void)f; (void)i; (void)d; (void)n; (void)r; (void)c; return S_OK; }
static HRESULT STDMETHODCALLTYPE preNew(IFileOperationProgressSink *s, DWORD f, IShellItem *d, LPCWSTR n) { (void)s; (void)f; (void)d; (void)n; return S_OK; }
static HRESULT STDMETHODCALLTYPE postNew(IFileOperationProgressSink *s, DWORD f, IShellItem *d, LPCWSTR n, LPCWSTR t, DWORD a, HRESULT r, IShellItem *c) { (void)s; (void)f; (void)d; (void)n; (void)t; (void)a; (void)r; (void)c; return S_OK; }
static HRESULT STDMETHODCALLTYPE progress(IFileOperationProgressSink *s, UINT total, UINT done) { (void)s; (void)total; (void)done; return S_OK; }

// Windows drops this flag when it is about to delete the item for good: the bin
// is turned off, the item is too large for it, or the drive has none.
static HRESULT STDMETHODCALLTYPE preDelete(IFileOperationProgressSink *self, DWORD flags, IShellItem *item) {
    (void)self; (void)item;
    return flags & TSF_DELETE_RECYCLE_IF_POSSIBLE ? S_OK : E_ABORT;
}

static HRESULT STDMETHODCALLTYPE postDelete(IFileOperationProgressSink *self, DWORD flags, IShellItem *item, HRESULT code, IShellItem *created) {
    (void)flags; (void)item;
    Sink *sink = (Sink *)self;
    if (FAILED(code)) { sink->result = code; return S_OK; }
    PWSTR path = NULL;
    HRESULT named = created ? IShellItem_GetDisplayName(created, SIGDN_FILESYSPATH, &path) : E_UNEXPECTED;
    if (SUCCEEDED(named)) sink->result = wcscpy_s(sink->destination, sink->capacity, path) == 0 ? S_OK : E_UNEXPECTED;
    CoTaskMemFree(path);
    return S_OK;
}

static IFileOperationProgressSinkVtbl table = {
    query, count, count, simple, finish, preRename, postRename, preMove, postMove, preMove, postMove,
    preDelete, postDelete, preNew, postNew, progress, simple, simple, simple
};

typedef struct { const wchar_t *path; int recycle; wchar_t *destination; size_t capacity; HRESULT result; } Request;

static HRESULT perform(Request *request) {
    IFileOperation *operation = NULL;
    IShellItem *item = NULL;
    Sink sink = { { &table }, request->destination, request->capacity, E_ABORT };
    HRESULT code = CoCreateInstance(&CLSID_FileOperation, NULL, CLSCTX_ALL, &IID_IFileOperation, (void **)&operation);
    if (FAILED(code)) return code;
    DWORD flags = FOF_NO_UI | FOFX_EARLYFAILURE | (request->recycle ? FOF_ALLOWUNDO | FOFX_RECYCLEONDELETE : 0);
    code = IFileOperation_SetOperationFlags(operation, flags);
    if (SUCCEEDED(code)) code = SHCreateItemFromParsingName(request->path, NULL, &IID_IShellItem, (void **)&item);
    if (SUCCEEDED(code)) code = IFileOperation_DeleteItem(operation, item, &sink.base);
    if (SUCCEEDED(code)) code = IFileOperation_PerformOperations(operation);
    if (SUCCEEDED(code)) code = sink.result;
    if (item) IShellItem_Release(item);
    IFileOperation_Release(operation);
    return code;
}

static DWORD WINAPI run(void *context) {
    Request *request = context;
    HRESULT code = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (SUCCEEDED(code)) { code = perform(request); CoUninitialize(); }
    request->result = code;
    return 0;
}

// The shell wants a thread with its own rules; the caller's may have others.
int32_t airoom_move_to_recycle_bin(const wchar_t *path, int recycle, wchar_t *destination, size_t capacity) {
    Request request = { path, recycle, destination, capacity, E_FAIL };
    if (capacity) destination[0] = 0;
    HANDLE thread = CreateThread(NULL, 0, run, &request, 0, NULL);
    if (!thread) return HRESULT_FROM_WIN32(GetLastError());
    WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
    return request.result;
}
#endif
