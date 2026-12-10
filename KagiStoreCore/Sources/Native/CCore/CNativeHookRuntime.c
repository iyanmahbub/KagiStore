// Copyright (c) KagiStore. All rights reserved.

#include "CNativeHookRuntime.h"

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_region.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct kagi_native_owned_rebinding {
    char *symbol_name;
    void *replacement;
    void **original;
} kagi_native_owned_rebinding_t;

static pthread_mutex_t kagi_native_rebinding_lock = PTHREAD_MUTEX_INITIALIZER;
static kagi_native_owned_rebinding_t *kagi_native_rebindings = NULL;
static size_t kagi_native_rebinding_count = 0;
static int kagi_native_callback_registered = 0;

static int kagi_native_rebind_image(
    const struct mach_header *header,
    intptr_t slide
);

static int kagi_native_rebind_image_locked(
    const struct mach_header *header,
    intptr_t slide
);

static void kagi_native_image_added(const struct mach_header *header, intptr_t slide) {
    (void)kagi_native_rebind_image(header, slide);
}

static int kagi_native_page_protection(uintptr_t address, vm_prot_t *protection) {
    if (protection == NULL) {
        return 0;
    }
    mach_vm_address_t region_address = (mach_vm_address_t)address;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t region_info = {0};
    mach_msg_type_number_t info_count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object_name = MACH_PORT_NULL;
    const kern_return_t status = mach_vm_region(
        mach_task_self(),
        &region_address,
        &region_size,
        VM_REGION_BASIC_INFO_64,
        (vm_region_info_t)&region_info,
        &info_count,
        &object_name
    );
    if (object_name != MACH_PORT_NULL) {
        (void)mach_port_deallocate(mach_task_self(), object_name);
    }
    if (status != KERN_SUCCESS || region_size == 0 || address < region_address
        || (mach_vm_address_t)address - region_address >= region_size
        || (region_info.protection & VM_PROT_READ) == 0) {
        return 0;
    }
    *protection = region_info.protection;
    return 1;
}

static int kagi_native_write_slot(
    uintptr_t *slot,
    void *replacement,
    void **original
) {
    if (slot == NULL || replacement == NULL) {
        return 0;
    }
    void *previous = (void *)*slot;
    if (previous == replacement) {
        return 0;
    }

    const uintptr_t page_size = (uintptr_t)getpagesize();
    if (page_size == 0 || (page_size & (page_size - 1U)) != 0) {
        return 0;
    }
    const uintptr_t slot_address = (uintptr_t)slot;
    if (slot_address > UINTPTR_MAX - sizeof(*slot)) {
        return 0;
    }
    const uintptr_t page_start = slot_address & ~(page_size - 1U);
    if (page_start > UINTPTR_MAX - page_size
        || slot_address + sizeof(*slot) > page_start + page_size) {
        return 0;
    }
    vm_prot_t original_protection = 0;
    if (!kagi_native_page_protection(page_start, &original_protection)) {
        return 0;
    }
    if (vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            false,
            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
        ) != KERN_SUCCESS) {
        return 0;
    }

    *slot = (uintptr_t)replacement;
    if (vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            false,
            original_protection
        ) != KERN_SUCCESS) {
        (void)vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            false,
            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY
        );
        *slot = (uintptr_t)previous;
        (void)vm_protect(
            mach_task_self(),
            (vm_address_t)page_start,
            (vm_size_t)page_size,
            false,
            original_protection
        );
        return 0;
    }
    if (original != NULL && *original == NULL) {
        *original = previous;
    }
    return 1;
}

static int kagi_native_apply_slide(uint64_t address, intptr_t slide, uintptr_t *result) {
    if (result == NULL || address != (uint64_t)(uintptr_t)address) {
        return 0;
    }
    uintptr_t adjusted = (uintptr_t)address;
    if (slide >= 0) {
        const uintptr_t delta = (uintptr_t)slide;
        if (adjusted > UINTPTR_MAX - delta) {
            return 0;
        }
        adjusted += delta;
    } else {
        const uintptr_t delta = (uintptr_t)(-(slide + 1)) + 1U;
        if (adjusted < delta) {
            return 0;
        }
        adjusted -= delta;
    }
    *result = adjusted;
    return 1;
}

static int kagi_native_add_offset(uintptr_t base, uint64_t offset, uintptr_t *result) {
    if (result == NULL || offset != (uint64_t)(uintptr_t)offset
        || base > UINTPTR_MAX - (uintptr_t)offset) {
        return 0;
    }
    *result = base + (uintptr_t)offset;
    return 1;
}

static int kagi_native_rebind_image_locked(
    const struct mach_header *header,
    intptr_t slide
) {
    if (header == NULL || header->magic != MH_MAGIC_64) {
        return 0;
    }

    const struct mach_header_64 *header_64 = (const struct mach_header_64 *)header;
    uintptr_t command_start = (uintptr_t)header;
    if (command_start > UINTPTR_MAX - sizeof(*header_64)) {
        return 0;
    }
    command_start += sizeof(*header_64);
    if (header_64->sizeofcmds > UINTPTR_MAX - command_start) {
        return 0;
    }
    const uint8_t *command_bytes = (const uint8_t *)command_start;
    const uint8_t *command_end = (const uint8_t *)(command_start + header_64->sizeofcmds);
    const struct segment_command_64 *linkedit_segment = NULL;
    const struct symtab_command *symbol_table_command = NULL;
    const struct dysymtab_command *dynamic_symbol_table_command = NULL;
    const uint8_t *cursor = command_bytes;

    for (uint32_t index = 0; index < header_64->ncmds; ++index) {
        if (cursor > command_end || (size_t)(command_end - cursor) < sizeof(struct load_command)) {
            return 0;
        }
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmdsize < sizeof(struct load_command)
            || (size_t)(command_end - cursor) < command->cmdsize) {
            return 0;
        }
        if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if (strncmp(segment->segname, SEG_LINKEDIT, sizeof(segment->segname)) == 0) {
                linkedit_segment = segment;
            }
        } else if (command->cmd == LC_SYMTAB && command->cmdsize >= sizeof(struct symtab_command)) {
            symbol_table_command = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB && command->cmdsize >= sizeof(struct dysymtab_command)) {
            dynamic_symbol_table_command = (const struct dysymtab_command *)command;
        }
        cursor += command->cmdsize;
    }
    if (cursor != command_end || linkedit_segment == NULL || symbol_table_command == NULL
        || dynamic_symbol_table_command == NULL) {
        return 0;
    }

    if (linkedit_segment->vmaddr < linkedit_segment->fileoff) {
        return 0;
    }
    uintptr_t linkedit_base = 0;
    if (!kagi_native_apply_slide(
            linkedit_segment->vmaddr - linkedit_segment->fileoff,
            slide,
            &linkedit_base
        )
        || linkedit_segment->filesize > UINTPTR_MAX - linkedit_base) {
        return 0;
    }
    const uint64_t symbol_bytes = (uint64_t)symbol_table_command->nsyms * sizeof(struct nlist_64);
    const uint64_t indirect_symbol_bytes =
        (uint64_t)dynamic_symbol_table_command->nindirectsyms * sizeof(uint32_t);
    if (symbol_table_command->symoff > linkedit_segment->filesize
        || symbol_bytes > linkedit_segment->filesize - symbol_table_command->symoff
        || symbol_table_command->stroff > linkedit_segment->filesize
        || symbol_table_command->strsize > linkedit_segment->filesize - symbol_table_command->stroff
        || dynamic_symbol_table_command->indirectsymoff > linkedit_segment->filesize
        || indirect_symbol_bytes > linkedit_segment->filesize - dynamic_symbol_table_command->indirectsymoff) {
        return 0;
    }
    uintptr_t symbols_address = 0;
    uintptr_t strings_address = 0;
    uintptr_t indirect_symbols_address = 0;
    if (!kagi_native_add_offset(linkedit_base, symbol_table_command->symoff, &symbols_address)
        || !kagi_native_add_offset(linkedit_base, symbol_table_command->stroff, &strings_address)
        || !kagi_native_add_offset(
            linkedit_base,
            dynamic_symbol_table_command->indirectsymoff,
            &indirect_symbols_address
        )) {
        return 0;
    }
    const struct nlist_64 *symbols = (const struct nlist_64 *)symbols_address;
    const char *strings = (const char *)strings_address;
    const uint32_t *indirect_symbols = (const uint32_t *)indirect_symbols_address;

    int replacements = 0;
    cursor = command_bytes;
    for (uint32_t command_index = 0; command_index < header_64->ncmds; ++command_index) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64 && command->cmdsize >= sizeof(struct segment_command_64)) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            const uint64_t section_bytes = (uint64_t)segment->nsects * sizeof(struct section_64);
            if (sizeof(struct segment_command_64) + section_bytes > command->cmdsize) {
                return replacements;
            }
            const struct section_64 *sections = (const struct section_64 *)(segment + 1);
            for (uint32_t section_index = 0; section_index < segment->nsects; ++section_index) {
                const struct section_64 *section = &sections[section_index];
                const uint32_t section_type = section->flags & SECTION_TYPE;
                if (section_type != S_LAZY_SYMBOL_POINTERS && section_type != S_NON_LAZY_SYMBOL_POINTERS) {
                    continue;
                }
                if (section->addr < segment->vmaddr
                    || section->addr - segment->vmaddr > segment->vmsize
                    || section->size > segment->vmsize - (section->addr - segment->vmaddr)
                    || section->size % sizeof(uintptr_t) != 0) {
                    continue;
                }
                const uint64_t pointer_count = section->size / sizeof(uintptr_t);
                if ((uint64_t)section->reserved1 + pointer_count
                    > dynamic_symbol_table_command->nindirectsyms) {
                    continue;
                }
                uintptr_t slots_address = 0;
                if (!kagi_native_apply_slide(section->addr, slide, &slots_address)
                    || section->size > (uint64_t)(UINTPTR_MAX - slots_address)) {
                    continue;
                }
                uintptr_t *slots = (uintptr_t *)slots_address;
                for (uint64_t pointer_index = 0; pointer_index < pointer_count; ++pointer_index) {
                    const uint32_t symbol_index = indirect_symbols[section->reserved1 + pointer_index];
                    if ((symbol_index & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) != 0
                        || symbol_index >= symbol_table_command->nsyms) {
                        continue;
                    }
                    const uint32_t string_index = symbols[symbol_index].n_un.n_strx;
                    if (string_index >= symbol_table_command->strsize) {
                        continue;
                    }
                    const char *symbol_name = strings + string_index;
                    const size_t remaining = symbol_table_command->strsize - string_index;
                    if (remaining < 2 || symbol_name[0] != '_' || memchr(symbol_name, '\0', remaining) == NULL) {
                        continue;
                    }
                    for (size_t binding_index = 0; binding_index < kagi_native_rebinding_count; ++binding_index) {
                        const kagi_native_owned_rebinding_t *binding = &kagi_native_rebindings[binding_index];
                        if (strcmp(symbol_name + 1, binding->symbol_name) == 0) {
                            replacements += kagi_native_write_slot(
                                &slots[pointer_index],
                                binding->replacement,
                                binding->original
                            );
                        }
                    }
                }
            }
        }
        cursor += command->cmdsize;
    }
    return replacements;
}

static int kagi_native_rebind_image(
    const struct mach_header *header,
    intptr_t slide
) {
    pthread_mutex_lock(&kagi_native_rebinding_lock);
    const int replacements = kagi_native_rebind_image_locked(header, slide);
    pthread_mutex_unlock(&kagi_native_rebinding_lock);
    return replacements;
}

int kagi_native_rebind_symbols(const kagi_native_rebinding_t *bindings, size_t binding_count) {
    if (bindings == NULL || binding_count == 0
        || binding_count > SIZE_MAX / sizeof(kagi_native_owned_rebinding_t)) {
        return -1;
    }

    kagi_native_owned_rebinding_t *staged = (kagi_native_owned_rebinding_t *)calloc(
        binding_count,
        sizeof(*staged)
    );
    if (staged == NULL) {
        return -1;
    }
    for (size_t index = 0; index < binding_count; ++index) {
        if (bindings[index].symbol_name == NULL || bindings[index].symbol_name[0] == '\0'
            || bindings[index].replacement == NULL) {
            for (size_t staged_index = 0; staged_index < index; ++staged_index) {
                free(staged[staged_index].symbol_name);
            }
            free(staged);
            return -1;
        }
        staged[index].symbol_name = strdup(bindings[index].symbol_name);
        if (staged[index].symbol_name == NULL) {
            for (size_t staged_index = 0; staged_index < index; ++staged_index) {
                free(staged[staged_index].symbol_name);
            }
            free(staged);
            return -1;
        }
        staged[index].replacement = bindings[index].replacement;
        staged[index].original = bindings[index].original;
    }

    pthread_mutex_lock(&kagi_native_rebinding_lock);
    if (binding_count > SIZE_MAX - kagi_native_rebinding_count) {
        pthread_mutex_unlock(&kagi_native_rebinding_lock);
        for (size_t index = 0; index < binding_count; ++index) free(staged[index].symbol_name);
        free(staged);
        return -1;
    }
    const size_t previous_count = kagi_native_rebinding_count;
    const size_t new_count = previous_count + binding_count;
    if (new_count > SIZE_MAX / sizeof(*kagi_native_rebindings)) {
        pthread_mutex_unlock(&kagi_native_rebinding_lock);
        for (size_t index = 0; index < binding_count; ++index) free(staged[index].symbol_name);
        free(staged);
        return -1;
    }
    kagi_native_owned_rebinding_t *expanded = (kagi_native_owned_rebinding_t *)realloc(
        kagi_native_rebindings,
        new_count * sizeof(*expanded)
    );
    if (expanded == NULL) {
        pthread_mutex_unlock(&kagi_native_rebinding_lock);
        for (size_t index = 0; index < binding_count; ++index) free(staged[index].symbol_name);
        free(staged);
        return -1;
    }
    kagi_native_rebindings = expanded;
    memcpy(kagi_native_rebindings + previous_count, staged, binding_count * sizeof(*staged));
    kagi_native_rebinding_count = new_count;
    const int needs_callback = !kagi_native_callback_registered;
    kagi_native_callback_registered = 1;
    pthread_mutex_unlock(&kagi_native_rebinding_lock);
    free(staged);

    if (needs_callback) {
        _dyld_register_func_for_add_image(kagi_native_image_added);
    } else {
        const uint32_t image_count = _dyld_image_count();
        for (uint32_t index = 0; index < image_count; ++index) {
            (void)kagi_native_rebind_image(
                _dyld_get_image_header(index),
                _dyld_get_image_vmaddr_slide(index)
            );
        }
    }
    return 0;
}
