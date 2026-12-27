// SpeakerInit: give OpenCore's AudioDxe a working speaker on the UX582 (Realtek ALC294).
// AudioDxe does not set these coefficients, so the start sound played into a silent speaker. They last until power-off, and macOS relies on them too.
// Load after AudioDxe.efi. Any other codec is left alone.
// Build:
//   clang --target=x86_64-unknown-windows -ffreestanding -Os -c SpeakerInit.c
//   lld-link /subsystem:efi_boot_service_driver /entry:start /nodefaultlib /Brepro /out:SpeakerInit.efi SpeakerInit.o
#include <stdint.h>
typedef uint64_t EFI_STATUS;
typedef struct { uint32_t a; uint16_t b, c; uint8_t d[8]; } GUID;
#define API __attribute__((ms_abi))
typedef struct HdaIo {
  void *GetAddress;
  EFI_STATUS(API *Send)(struct HdaIo *, uint8_t node, uint32_t verb, uint32_t *reply);
} HdaIo;
typedef void *(*Slot);
enum { FreePool = 6, CreateEvent = 7, HandleProtocol = 16, RegisterProtocolNotify = 18, LocateHandleBuffer = 36 };
static GUID AudioIoId = {0x22266891, 0x2032, 0x4BAE, {0xB7, 0xB5, 0x43, 0x74, 0xE7, 0x32, 0x09, 0x49}};
static GUID HdaIoId = {0xA090D7F9, 0xB50A, 0x4EA1, {0xBD, 0xE9, 0x1A, 0xA5, 0xE9, 0x81, 0x2F, 0x45}};
static Slot Boot;

static uint32_t send(HdaIo *io, uint8_t node, uint32_t verb) {
  uint32_t reply = 0;
  io->Send(io, node, verb, &reply);
  return reply;
}

static API void ready(void *event, void *context) {
  uint64_t count = 0;
  void **handles = 0;
  (void)event, (void)context;
  if (((EFI_STATUS(API *)(int, GUID *, void *, uint64_t *, void ***))Boot[LocateHandleBuffer])(2, &HdaIoId, 0, &count, &handles)) return;
  for (uint64_t i = 0; i < count; i++) {
    HdaIo *io = 0;
    if (((EFI_STATUS(API *)(void *, GUID *, HdaIo **))Boot[HandleProtocol])(handles[i], &HdaIoId, &io)) continue;
    if (send(io, 0, 0xF0000) != 0x10EC0294) continue;
    static const uint32_t set[] = {0x5000F, 0x47774, 0x50045, 0x45289, 0x5001B, 0x44E4B};
    for (unsigned k = 0; k < sizeof set / sizeof *set; k++) send(io, 0x20, set[k]);
  }
  ((EFI_STATUS(API *)(void *))Boot[FreePool])(handles);
}

API EFI_STATUS start(void *image, uint8_t *table) {
  void *event = 0, *key = 0;
  (void)image;
  Boot = (Slot)(*(uint8_t **)(table + 96) + 24);
  EFI_STATUS status = ((EFI_STATUS(API *)(uint32_t, uint64_t, API void (*)(void *, void *), void *, void **))Boot[CreateEvent])(0x200, 8, ready, 0, &event);
  if (status) return status;
  return ((EFI_STATUS(API *)(GUID *, void *, void **))Boot[RegisterProtocolNotify])(&AudioIoId, event, &key);
}
