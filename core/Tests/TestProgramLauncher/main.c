/* A real Windows program that runs the shell script next to it, so the tests can
   use one script on every system. `tool.exe` runs `tool`, whose first line names
   the shell: #!C:/Program Files/Git/usr/bin/sh.exe
   The shell inherits the standard streams, and its exit code is returned. */
#ifdef _WIN32
#include <windows.h>
#include <wchar.h>

static wchar_t self[32768], shell[4096], line[40000], path[40000], folder[4096];

int wmain(void) {
    DWORD length = GetModuleFileNameW(NULL, self, 32768);
    if (length < 5 || length >= 32768) return 120;
    self[length - 4] = 0;

    char head[4096];
    DWORD count = 0;
    HANDLE script = CreateFileW(self, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    if (script == INVALID_HANDLE_VALUE || !ReadFile(script, head, sizeof head - 1, &count, NULL)) return 121;
    CloseHandle(script);
    head[count] = 0;
    char *end = strchr(head, '\n');
    if (strncmp(head, "#!", 2) != 0 || !end) return 122;
    *end = 0;
    if (!MultiByteToWideChar(CP_UTF8, 0, head + 2, -1, shell, 4096)) return 122;

    /* The script calls cat, sleep and so on, whatever PATH this program was given. */
    wcscpy_s(folder, 4096, shell);
    wchar_t *slash = wcsrchr(folder, L'/');
    if (slash) *slash = 0;
    for (wchar_t *c = folder; *c; c++) if (*c == L'/') *c = L'\\';
    DWORD given = GetEnvironmentVariableW(L"PATH", path, 30000);
    static wchar_t joined[45000];
    swprintf_s(joined, 45000, L"%s;%s", folder, given ? path : L"");
    SetEnvironmentVariableW(L"PATH", joined);
    SetEnvironmentVariableW(L"MSYS", L"noglob");
    SetEnvironmentVariableW(L"PYTHONUTF8", L"1");

    /* Hand the rest of our own command line on as it is. */
    const wchar_t *rest = GetCommandLineW();
    if (*rest == L'"') { rest = wcschr(rest + 1, L'"'); rest = rest ? rest + 1 : L""; }
    else while (*rest && *rest != L' ') rest++;
    swprintf_s(line, 40000, L"\"%s\" \"%s\"%s", shell, self, rest);

    STARTUPINFOW startup = { sizeof startup };
    startup.dwFlags = STARTF_USESTDHANDLES;
    startup.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
    startup.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
    startup.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    PROCESS_INFORMATION child;
    if (!CreateProcessW(shell, line, NULL, NULL, TRUE, 0, NULL, NULL, &startup, &child)) return 123;
    /* Let the shell alone hold the streams, so that it can close them. */
    CloseHandle(startup.hStdInput);
    CloseHandle(startup.hStdOutput);
    CloseHandle(startup.hStdError);
    WaitForSingleObject(child.hProcess, INFINITE);
    DWORD status = 124;
    GetExitCodeProcess(child.hProcess, &status);
    return (int)status;
}
#else
int main(void) { return 0; }
#endif
