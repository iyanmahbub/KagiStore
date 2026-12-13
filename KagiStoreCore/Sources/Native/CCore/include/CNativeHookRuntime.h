// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_NATIVE_HOOK_RUNTIME_H
#define KAGI_NATIVE_HOOK_RUNTIME_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct kagi_native_rebinding {
    const char *symbol_name;
    void *replacement;
    void **original;
} kagi_native_rebinding_t;

int kagi_native_rebind_symbols(const kagi_native_rebinding_t *bindings, size_t binding_count);

#ifdef __cplusplus
}
#endif

#endif
