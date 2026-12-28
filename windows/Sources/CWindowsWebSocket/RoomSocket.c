#include "RoomSocket.h"
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <winhttp.h>
#include <stdlib.h>

struct RoomSocket {
    HINTERNET session;
    HINTERNET connection;
    HINTERNET webSocket;
};

void room_socket_free(RoomSocket *socket) {
    if (!socket) return;
    if (socket->webSocket) WinHttpCloseHandle(socket->webSocket);
    if (socket->connection) WinHttpCloseHandle(socket->connection);
    if (socket->session) WinHttpCloseHandle(socket->session);
    free(socket);
}

uint32_t room_socket_open(uint16_t port, RoomSocket **result) {
    *result = NULL;
    if (port < 1024) return ERROR_INVALID_PARAMETER;
    RoomSocket *link = calloc(1, sizeof(*link));
    if (!link) return ERROR_NOT_ENOUGH_MEMORY;
    HINTERNET request = NULL;
    DWORD status = 0, size = sizeof(status), error = 0;
    DWORD disabled = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
    DWORD closeTimeout = 700;

    // Never send OBS/VTS data to a proxy, follow a redirect or offer the
    // current user's Windows credentials to an unexpected local HTTP server.
    link->session = WinHttpOpen(L"AI Room", WINHTTP_ACCESS_TYPE_NO_PROXY,
                                WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!link->session || !WinHttpSetTimeouts(link->session, 1500, 2000, 3000, 3000)) goto fail;
    link->connection = WinHttpConnect(link->session, L"127.0.0.1", port, 0);
    if (!link->connection) goto fail;
    request = WinHttpOpenRequest(link->connection, L"GET", L"/", NULL, WINHTTP_NO_REFERER,
                                 WINHTTP_DEFAULT_ACCEPT_TYPES, 0);
    if (!request ||
        !WinHttpSetOption(request, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled)) ||
        !WinHttpSetOption(request, WINHTTP_OPTION_UPGRADE_TO_WEB_SOCKET, NULL, 0) ||
        !WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !WinHttpReceiveResponse(request, NULL) ||
        !WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                             WINHTTP_HEADER_NAME_BY_INDEX, &status, &size, WINHTTP_NO_HEADER_INDEX)) goto fail;
    if (status != 101) {
        error = ERROR_WINHTTP_INVALID_SERVER_RESPONSE;
        goto fail;
    }
    link->webSocket = WinHttpWebSocketCompleteUpgrade(request, 0);
    if (!link->webSocket ||
        !WinHttpSetOption(link->webSocket, WINHTTP_OPTION_WEB_SOCKET_CLOSE_TIMEOUT,
                          &closeTimeout, sizeof(closeTimeout))) goto fail;
    WinHttpCloseHandle(request);
    *result = link;
    return ERROR_SUCCESS;

fail:
    if (error == 0) error = GetLastError();
    if (request) WinHttpCloseHandle(request);
    room_socket_free(link);
    return error ? error : ERROR_CONNECTION_ABORTED;
}

uint32_t room_socket_write(RoomSocket *socket, const uint8_t *bytes, uint32_t count) {
    return WinHttpWebSocketSend(socket->webSocket, WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE,
                                (void *)bytes, count);
}

uint32_t room_socket_read(RoomSocket *socket, uint8_t *bytes, uint32_t capacity, uint32_t *count, int *complete) {
    DWORD received = 0;
    WINHTTP_WEB_SOCKET_BUFFER_TYPE kind;
    DWORD error = WinHttpWebSocketReceive(socket->webSocket, bytes, capacity, &received, &kind);
    if (error != ERROR_SUCCESS) return error;
    if (kind == WINHTTP_WEB_SOCKET_CLOSE_BUFFER_TYPE) return ERROR_GRACEFUL_DISCONNECT;
    *count = received;
    *complete = kind == WINHTTP_WEB_SOCKET_UTF8_MESSAGE_BUFFER_TYPE ||
                kind == WINHTTP_WEB_SOCKET_BINARY_MESSAGE_BUFFER_TYPE;
    return ERROR_SUCCESS;
}

void room_socket_close(RoomSocket *socket) {
    WinHttpWebSocketClose(socket->webSocket, WINHTTP_WEB_SOCKET_SUCCESS_CLOSE_STATUS, NULL, 0);
}
