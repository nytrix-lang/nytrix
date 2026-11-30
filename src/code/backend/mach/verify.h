/*
 * Interface for verifying relocatable ELF64 objects emitted by the x86-64 backend.
 */
#ifndef NYR_MACH_VERIFY_H
#define NYR_MACH_VERIFY_H

#include <stdbool.h>
#include <stddef.h>

/* Validate the relationships which the x86-64 relocatable ELF emitter relies
 * on: section ranges and names, symbol tables, and relocation destinations.
 * The byte-based entry point is also useful for injecting malformed objects
 * into the backend's verifier tests. */
bool nyr_elf64_verify_relocatable_bytes(const void *data, size_t length,
                                         char *err, size_t err_len);
bool nyr_elf64_verify_relocatable_file(const char *path, char *err,
                                        size_t err_len);

#endif
