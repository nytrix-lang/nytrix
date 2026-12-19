#ifndef NYTRIX_TEST_FFI_ENUMS_H
#define NYTRIX_TEST_FFI_ENUMS_H

typedef enum {
    FFI_ENUM_NEG = -7,
    FFI_ENUM_NEG_NEXT,
    FFI_ENUM_NEG_ALIAS = FFI_ENUM_NEG,
    FFI_ENUM_LAST_NEG = -1,
    FFI_ENUM_ZERO,
    FFI_ENUM_POS = 18,
    FFI_ENUM_ALIAS = FFI_ENUM_POS,
    FFI_ENUM_MASK = 1 << 5
} FfiEnum;

/* Header-only helpers must not interrupt subsequent constant imports. */
static inline int ffi_enum_helper(int value) {
    switch (value) {
    case FFI_ENUM_NEG: return 7;
    default: break;
    }
    for (int i = 0; i < value; ++i) {
        value -= 1;
    }
    return value;
}

enum { FFI_ENUM_AFTER_INLINE = 41 };

#endif
