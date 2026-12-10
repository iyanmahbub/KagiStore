// Copyright (c) KagiStore. All rights reserved.

#include "CNativeSigner.h"

#include <mach-o/fat.h>
#include <mach-o/loader.h>

#include <stdbool.h>
#include <string.h>

static uint16_t kagi_native_read_u16(const uint8_t *bytes, bool little_endian) {
    if (little_endian) {
        return (uint16_t)((uint16_t)bytes[0] | ((uint16_t)bytes[1] << 8));
    }
    return (uint16_t)(((uint16_t)bytes[0] << 8) | (uint16_t)bytes[1]);
}

static uint32_t kagi_native_read_u32(const uint8_t *bytes, bool little_endian) {
    if (little_endian) {
        return (uint32_t)bytes[0]
            | ((uint32_t)bytes[1] << 8)
            | ((uint32_t)bytes[2] << 16)
            | ((uint32_t)bytes[3] << 24);
    }
    return ((uint32_t)bytes[0] << 24)
        | ((uint32_t)bytes[1] << 16)
        | ((uint32_t)bytes[2] << 8)
        | (uint32_t)bytes[3];
}

static uint64_t kagi_native_read_u64(const uint8_t *bytes, bool little_endian) {
    const uint64_t first = kagi_native_read_u32(bytes, little_endian);
    const uint64_t second = kagi_native_read_u32(bytes + 4, little_endian);
    return little_endian ? first | (second << 32) : (first << 32) | second;
}

static bool kagi_native_macho_slice(
    const uint8_t *bytes,
    size_t length,
    kagi_native_macho_info_t *output
) {
    if (bytes == NULL || output == NULL || length < 28) {
        return false;
    }
    const uint32_t raw_magic = kagi_native_read_u32(bytes, true);
    bool little_endian = true;
    bool is_64_bit = false;
    switch (raw_magic) {
        case MH_MAGIC:
            little_endian = true;
            break;
        case MH_MAGIC_64:
            little_endian = true;
            is_64_bit = true;
            break;
        case MH_CIGAM:
            little_endian = false;
            break;
        case MH_CIGAM_64:
            little_endian = false;
            is_64_bit = true;
            break;
        default:
            return false;
    }

    const size_t header_length = is_64_bit ? 32U : 28U;
    if (length < header_length) {
        return false;
    }
    const uint32_t file_type = kagi_native_read_u32(bytes + 12, little_endian);
    const uint32_t command_count = kagi_native_read_u32(bytes + 16, little_endian);
    const uint32_t command_bytes = kagi_native_read_u32(bytes + 20, little_endian);
    if ((uint64_t)header_length + command_bytes > length) {
        return false;
    }

    size_t command_offset = header_length;
    const size_t command_end = header_length + command_bytes;
    bool has_signature = false;
    for (uint32_t index = 0; index < command_count; ++index) {
        if (command_offset > command_end || command_end - command_offset < 8) {
            return false;
        }
        const uint32_t command = kagi_native_read_u32(bytes + command_offset, little_endian);
        const uint32_t command_length = kagi_native_read_u32(bytes + command_offset + 4, little_endian);
        if (command_length < 8 || command_length > command_end - command_offset) {
            return false;
        }
        if (command == LC_CODE_SIGNATURE) {
            if (command_length < 16) {
                return false;
            }
            has_signature = true;
        }
        command_offset += command_length;
    }
    if (command_offset != command_end) {
        return false;
    }

    output->file_type = file_type;
    output->load_command_count = command_count;
    output->architecture_count = 1;
    output->is_64_bit = is_64_bit ? 1 : 0;
    output->is_fat = 0;
    output->has_code_signature = has_signature ? 1 : 0;
    output->reserved = 0;
    return true;
}

kagi_native_status_t kagi_native_macho_inspect(
    const uint8_t *input,
    size_t input_length,
    kagi_native_macho_info_t *output
) {
    if (output == NULL) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }
    memset(output, 0, sizeof(*output));
    if (input == NULL || input_length < 4) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }

    const uint32_t little_magic = kagi_native_read_u32(input, true);
    if (little_magic == MH_MAGIC || little_magic == MH_MAGIC_64
        || little_magic == MH_CIGAM || little_magic == MH_CIGAM_64) {
        return kagi_native_macho_slice(input, input_length, output)
            ? KAGI_NATIVE_STATUS_OK
            : KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }

    const uint32_t big_magic = kagi_native_read_u32(input, false);
    const bool fat_little_endian = big_magic == FAT_CIGAM || big_magic == FAT_CIGAM_64;
    const bool is_fat_64 = big_magic == FAT_MAGIC_64 || big_magic == FAT_CIGAM_64;
    if (big_magic != FAT_MAGIC && big_magic != FAT_CIGAM
        && big_magic != FAT_MAGIC_64 && big_magic != FAT_CIGAM_64) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }
    if (input_length < 8) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }

    const uint32_t architecture_count = kagi_native_read_u32(input + 4, fat_little_endian);
    const size_t architecture_size = is_fat_64 ? 32U : 20U;
    const uint64_t architecture_table_end = 8U + (uint64_t)architecture_count * architecture_size;
    if (architecture_count == 0 || architecture_table_end > input_length) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }

    bool found_slice = false;
    bool any_signed_slice = false;
    kagi_native_macho_info_t first_slice = {0};
    for (uint32_t index = 0; index < architecture_count; ++index) {
        const size_t architecture_offset = 8 + (size_t)index * architecture_size;
        uint64_t slice_offset;
        uint64_t slice_length;
        if (is_fat_64) {
            slice_offset = kagi_native_read_u64(input + architecture_offset + 8, fat_little_endian);
            slice_length = kagi_native_read_u64(input + architecture_offset + 16, fat_little_endian);
        } else {
            slice_offset = kagi_native_read_u32(input + architecture_offset + 8, fat_little_endian);
            slice_length = kagi_native_read_u32(input + architecture_offset + 12, fat_little_endian);
        }
        if (slice_offset < architecture_table_end || slice_offset > input_length
            || slice_length > input_length - (size_t)slice_offset) {
            return KAGI_NATIVE_STATUS_MALFORMED_DATA;
        }
        kagi_native_macho_info_t current = {0};
        if (!kagi_native_macho_slice(input + (size_t)slice_offset, (size_t)slice_length, &current)) {
            return KAGI_NATIVE_STATUS_MALFORMED_DATA;
        }
        if (!found_slice) {
            first_slice = current;
            found_slice = true;
        }
        any_signed_slice = any_signed_slice || current.has_code_signature != 0;
    }
    if (!found_slice) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }
    *output = first_slice;
    output->architecture_count = architecture_count;
    output->is_fat = 1;
    output->has_code_signature = any_signed_slice ? 1 : 0;
    return KAGI_NATIVE_STATUS_OK;
}

static bool kagi_native_find_signature(
    const uint8_t *bytes,
    size_t start,
    size_t end,
    uint32_t signature,
    size_t *match
) {
    if (bytes == NULL || match == NULL || start > end || end - start < 4) {
        return false;
    }
    for (size_t offset = end - 4;; --offset) {
        if (bytes[offset] == (uint8_t)(signature & 0xffU)
            && bytes[offset + 1] == (uint8_t)((signature >> 8) & 0xffU)
            && bytes[offset + 2] == (uint8_t)((signature >> 16) & 0xffU)
            && bytes[offset + 3] == (uint8_t)((signature >> 24) & 0xffU)) {
            *match = offset;
            return true;
        }
        if (offset == start) {
            break;
        }
    }
    return false;
}

kagi_native_status_t kagi_native_zip_inspect(
    const uint8_t *input,
    size_t input_length,
    kagi_native_zip_info_t *output
) {
    if (output == NULL) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }
    memset(output, 0, sizeof(*output));
    if (input == NULL || input_length < 22) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }
    const size_t search_length = input_length < 22U + 65535U ? input_length : 22U + 65535U;
    const size_t search_start = input_length - search_length;
    size_t end_of_central_directory = 0;
    if (!kagi_native_find_signature(input, search_start, input_length, 0x06054b50U, &end_of_central_directory)
        || input_length - end_of_central_directory < 22) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }
    const uint16_t comment_length = kagi_native_read_u16(input + end_of_central_directory + 20, true);
    if ((size_t)comment_length != input_length - end_of_central_directory - 22U) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }

    const uint16_t current_disk = kagi_native_read_u16(input + end_of_central_directory + 4, true);
    const uint16_t directory_disk = kagi_native_read_u16(input + end_of_central_directory + 6, true);
    const uint16_t entries_on_disk = kagi_native_read_u16(input + end_of_central_directory + 8, true);
    const uint16_t total_entries = kagi_native_read_u16(input + end_of_central_directory + 10, true);
    const uint32_t directory_size_32 = kagi_native_read_u32(input + end_of_central_directory + 12, true);
    const uint32_t directory_offset_32 = kagi_native_read_u32(input + end_of_central_directory + 16, true);
    const bool has_zip64_locator = end_of_central_directory >= 20
        && kagi_native_read_u32(input + end_of_central_directory - 20, true) == 0x07064b50U;
    const bool has_zip64_sentinel = entries_on_disk == UINT16_MAX || total_entries == UINT16_MAX
        || directory_size_32 == UINT32_MAX || directory_offset_32 == UINT32_MAX;
    if (current_disk != 0 || directory_disk != 0) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }

    if (has_zip64_locator) {
        const size_t locator_offset = end_of_central_directory - 20;
        const uint32_t locator_disk = kagi_native_read_u32(input + locator_offset + 4, true);
        const uint64_t zip64_record_offset = kagi_native_read_u64(input + locator_offset + 8, true);
        const uint32_t disk_count = kagi_native_read_u32(input + locator_offset + 16, true);
        if (locator_disk != 0 || disk_count != 1 || zip64_record_offset > input_length
            || input_length - (size_t)zip64_record_offset < 56
            || kagi_native_read_u32(input + (size_t)zip64_record_offset, true) != 0x06064b50U) {
            return KAGI_NATIVE_STATUS_MALFORMED_DATA;
        }
        const uint64_t record_size = kagi_native_read_u64(input + (size_t)zip64_record_offset + 4, true);
        const uint64_t locator_position = (uint64_t)locator_offset;
        if (record_size < 44 || zip64_record_offset > locator_position
            || locator_position - zip64_record_offset < 12
            || record_size != locator_position - zip64_record_offset - 12) {
            return KAGI_NATIVE_STATUS_MALFORMED_DATA;
        }
        const uint32_t disk_number = kagi_native_read_u32(input + (size_t)zip64_record_offset + 16, true);
        const uint32_t directory_disk_number = kagi_native_read_u32(input + (size_t)zip64_record_offset + 20, true);
        const uint64_t on_disk_entries = kagi_native_read_u64(input + (size_t)zip64_record_offset + 24, true);
        const uint64_t entries = kagi_native_read_u64(input + (size_t)zip64_record_offset + 32, true);
        const uint64_t directory_size = kagi_native_read_u64(input + (size_t)zip64_record_offset + 40, true);
        const uint64_t directory_offset = kagi_native_read_u64(input + (size_t)zip64_record_offset + 48, true);
        if (disk_number != 0 || directory_disk_number != 0 || on_disk_entries != entries
            || directory_offset > zip64_record_offset || directory_size > zip64_record_offset - directory_offset) {
            return KAGI_NATIVE_STATUS_MALFORMED_DATA;
        }
        output->entry_count = entries;
        output->central_directory_offset = directory_offset;
        output->central_directory_size = directory_size;
        output->is_zip64 = 1;
        return KAGI_NATIVE_STATUS_OK;
    }

    if (has_zip64_sentinel || entries_on_disk != total_entries
        || directory_offset_32 > end_of_central_directory
        || directory_size_32 > end_of_central_directory - directory_offset_32) {
        return KAGI_NATIVE_STATUS_MALFORMED_DATA;
    }
    output->entry_count = total_entries;
    output->central_directory_offset = directory_offset_32;
    output->central_directory_size = directory_size_32;
    output->is_zip64 = 0;
    return KAGI_NATIVE_STATUS_OK;
}
