/*
 * ELF64 object consistency checks used by the standalone C compiler's
 * NYC_VERIFY=1 route. Keep these independent of the object writer so a
 * misplaced section, symbol or relocation is observable after emission.
 */
#include "code/backend/mach/verify.h"

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__)
#include <elf.h>

static bool elf_error(char *err, size_t len, const char *fmt, ...) {
  if (err && len) {
    va_list args;
    va_start(args, fmt);
    vsnprintf(err, len, fmt, args);
    va_end(args);
  }
  return false;
}

static bool elf_range(size_t total, uint64_t start, uint64_t size) {
  return start <= total && size <= total - (size_t)start;
}

static bool elf_cstring(const unsigned char *table, size_t size,
                        uint32_t offset) {
  return offset < size && memchr(table + offset, '\0', size - offset) != NULL;
}

/*
 * Relocation offsets refer to a field, rather than merely a byte inside a
 * section. The field must fit too, or the linker will read beyond the
 * section when resolving the relocation. Unknown relocation types are left
 * for the system linker, which may support vendor extensions.
 */
static size_t elf_relocation_field_width(uint32_t type) {
  switch (type) {
  case R_X86_64_64:
  case R_X86_64_PC64:
    return 8;
  case R_X86_64_PC32:
  case R_X86_64_PLT32:
  case R_X86_64_GOT32:
  case R_X86_64_GOTPCREL:
  case R_X86_64_32:
  case R_X86_64_32S:
  case R_X86_64_GOTPCRELX:
  case R_X86_64_REX_GOTPCRELX:
    return 4;
  case R_X86_64_16:
  case R_X86_64_PC16:
    return 2;
  case R_X86_64_8:
  case R_X86_64_PC8:
    return 1;
  default:
    return 1;
  }
}

bool nyr_elf64_verify_relocatable_bytes(const void *data, size_t length,
                                         char *err, size_t err_len) {
  if (!data || length < sizeof(Elf64_Ehdr))
    return elf_error(err, err_len, "ELF verify: header is missing or truncated");
  const unsigned char *bytes = data;
  Elf64_Ehdr h;
  memcpy(&h, bytes, sizeof(h));
  if (memcmp(h.e_ident, ELFMAG, SELFMAG) ||
      h.e_ident[EI_CLASS] != ELFCLASS64 ||
      h.e_ident[EI_DATA] != ELFDATA2LSB ||
      h.e_ident[EI_VERSION] != EV_CURRENT || h.e_version != EV_CURRENT ||
      h.e_type != ET_REL || h.e_machine != EM_X86_64 ||
      h.e_ehsize != sizeof(h) || h.e_shentsize != sizeof(Elf64_Shdr))
    return elf_error(err, err_len, "ELF verify: invalid ELF64 x86-64 relocatable header");
  if (!h.e_shnum || h.e_shstrndx == SHN_UNDEF ||
      h.e_shstrndx >= h.e_shnum ||
      !elf_range(length, h.e_shoff,
                 (uint64_t)h.e_shnum * sizeof(Elf64_Shdr)))
    return elf_error(err, err_len, "ELF verify: section header table is invalid");

  Elf64_Shdr *sections = malloc((size_t)h.e_shnum * sizeof(*sections));
  if (!sections)
    return elf_error(err, err_len, "ELF verify: out of memory for sections");
  memcpy(sections, bytes + (size_t)h.e_shoff,
         (size_t)h.e_shnum * sizeof(*sections));
  bool ok = true;
  const Elf64_Shdr *names = &sections[h.e_shstrndx];
  if (names->sh_type != SHT_STRTAB ||
      !elf_range(length, names->sh_offset, names->sh_size)) {
    ok = elf_error(err, err_len, "ELF verify: invalid section-name string table");
    goto done;
  }
  const unsigned char *name_bytes = bytes + (size_t)names->sh_offset;
  for (size_t i = 0; i < h.e_shnum; ++i) {
    const Elf64_Shdr *sec = &sections[i];
    if (!elf_cstring(name_bytes, (size_t)names->sh_size, sec->sh_name)) {
      ok = elf_error(err, err_len, "ELF verify: section %zu has invalid name", i);
      goto done;
    }
    if ((sec->sh_addralign &&
         (sec->sh_addralign & (sec->sh_addralign - 1)) != 0) ||
        (sec->sh_type != SHT_NOBITS &&
         !elf_range(length, sec->sh_offset, sec->sh_size))) {
      ok = elf_error(err, err_len, "ELF verify: section %zu has invalid range or alignment", i);
      goto done;
    }
    if ((sec->sh_type == SHT_SYMTAB || sec->sh_type == SHT_DYNSYM ||
         sec->sh_type == SHT_REL || sec->sh_type == SHT_RELA) &&
        sec->sh_link >= h.e_shnum) {
      ok = elf_error(err, err_len, "ELF verify: section %zu has invalid linked section", i);
      goto done;
    }
    if (sec->sh_entsize && sec->sh_size % sec->sh_entsize) {
      ok = elf_error(err, err_len, "ELF verify: section %zu has partial table entry", i);
      goto done;
    }
    if (sec->sh_type == SHT_SYMTAB || sec->sh_type == SHT_DYNSYM) {
      if (sec->sh_entsize != sizeof(Elf64_Sym) ||
          sections[sec->sh_link].sh_type != SHT_STRTAB ||
          sec->sh_info > sec->sh_size / sizeof(Elf64_Sym)) {
        ok = elf_error(err, err_len, "ELF verify: symbol table %zu has invalid metadata", i);
        goto done;
      }
      const Elf64_Shdr *strings = &sections[sec->sh_link];
      if (!elf_range(length, strings->sh_offset, strings->sh_size)) {
        ok = elf_error(err, err_len, "ELF verify: symbol table %zu string range invalid", i);
        goto done;
      }
      const unsigned char *str = bytes + (size_t)strings->sh_offset;
      size_t n = (size_t)(sec->sh_size / sizeof(Elf64_Sym));
      for (size_t j = 0; j < n; ++j) {
        Elf64_Sym sym;
        memcpy(&sym, bytes + (size_t)sec->sh_offset + j * sizeof(sym),
               sizeof(sym));
        if (!elf_cstring(str, (size_t)strings->sh_size, sym.st_name) ||
            (sym.st_shndx >= h.e_shnum && sym.st_shndx < SHN_LORESERVE) ||
            (j < sec->sh_info && ELF64_ST_BIND(sym.st_info) != STB_LOCAL)) {
          ok = elf_error(err, err_len, "ELF verify: symbol table %zu entry %zu is invalid", i, j);
          goto done;
        }
        if (sym.st_shndx > SHN_UNDEF && sym.st_shndx < h.e_shnum &&
            !elf_range((size_t)sections[sym.st_shndx].sh_size,
                       sym.st_value, sym.st_size)) {
          ok = elf_error(err, err_len, "ELF verify: symbol table %zu entry %zu exceeds section", i, j);
          goto done;
        }
      }
    }
    if (sec->sh_type == SHT_RELA || sec->sh_type == SHT_REL) {
      size_t entry_size = sec->sh_type == SHT_RELA
                              ? sizeof(Elf64_Rela) : sizeof(Elf64_Rel);
      if (sec->sh_entsize != entry_size ||
          sec->sh_info == SHN_UNDEF || sec->sh_info >= h.e_shnum ||
          sections[sec->sh_link].sh_type != SHT_SYMTAB) {
        ok = elf_error(err, err_len, "ELF verify: relocation table %zu has invalid metadata", i);
        goto done;
      }
      const Elf64_Shdr *symbols = &sections[sec->sh_link];
      size_t symbol_count = (size_t)(symbols->sh_size / sizeof(Elf64_Sym));
      size_t count = (size_t)(sec->sh_size / entry_size);
      for (size_t j = 0; j < count; ++j) {
        Elf64_Rel rel;
        memcpy(&rel, bytes + (size_t)sec->sh_offset + j * entry_size,
               sizeof(rel));
        if (!elf_range((size_t)sections[sec->sh_info].sh_size,
                       rel.r_offset,
                       elf_relocation_field_width(ELF64_R_TYPE(rel.r_info))) ||
            ELF64_R_SYM(rel.r_info) >= symbol_count) {
          ok = elf_error(err, err_len, "ELF verify: relocation table %zu entry %zu is invalid", i, j);
          goto done;
        }
      }
    }
  }
done:
  free(sections);
  return ok;
}

bool nyr_elf64_verify_relocatable_file(const char *path, char *err,
                                        size_t err_len) {
  if (!path)
    return elf_error(err, err_len, "ELF verify: missing output path");
  FILE *file = fopen(path, "rb");
  if (!file)
    return elf_error(err, err_len, "ELF verify: cannot open output object");
  bool ok = false;
  if (fseek(file, 0, SEEK_END) != 0)
    goto close_file;
  long size = ftell(file);
  if (size < 0 || (uintmax_t)size > SIZE_MAX || fseek(file, 0, SEEK_SET) != 0)
    goto close_file;
  unsigned char *data = malloc(size ? (size_t)size : 1);
  if (!data) {
    elf_error(err, err_len, "ELF verify: out of memory reading object");
    goto close_file;
  }
  if (fread(data, 1, (size_t)size, file) == (size_t)size && !ferror(file))
    ok = nyr_elf64_verify_relocatable_bytes(data, (size_t)size, err, err_len);
  else
    elf_error(err, err_len, "ELF verify: unable to read output object");
  free(data);
close_file:
  if (!ok && err && err_len && !err[0])
    snprintf(err, err_len, "ELF verify: unable to inspect output object");
  fclose(file);
  return ok;
}

#else
/*
 * The native x86-64 ELF writer is only enabled on hosts with ELF support.
 */
bool nyr_elf64_verify_relocatable_bytes(const void *data, size_t length,
                                         char *err, size_t err_len) {
  (void)data;
  (void)length;
  (void)err;
  (void)err_len;
  return true;
}
bool nyr_elf64_verify_relocatable_file(const char *path, char *err,
                                        size_t err_len) {
  (void)path;
  (void)err;
  (void)err_len;
  return true;
}
#endif
