#ifndef AIROOM_WINDOWS_SOCKET_H
#define AIROOM_WINDOWS_SOCKET_H

#include <stdint.h>

typedef struct RoomSocket RoomSocket;

// All status values are Win32 error codes. Only connect to IPv4 loopback.
uint32_t room_socket_open(uint16_t port, RoomSocket **result);
uint32_t room_socket_write(RoomSocket *socket, const uint8_t *bytes, uint32_t count);
uint32_t room_socket_read(RoomSocket *socket, uint8_t *bytes, uint32_t capacity, uint32_t *count, int *complete);
// May interrupt a pending read. Serialize with writes and wait for both before freeing.
void room_socket_close(RoomSocket *socket);
void room_socket_free(RoomSocket *socket);

#endif
