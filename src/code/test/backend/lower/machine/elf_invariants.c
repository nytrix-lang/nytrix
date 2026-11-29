/*
 * Malformed ELF objects must fail NYC_VERIFY's post-emission consistency
 * checker. These mutations test the validator itself, independently of the
 * compiler and assembler which normally produce valid ELF.
 */
#include "code/backend/mach/verify.h"

#if defined(__linux__)
#include <elf.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

enum { OBJECT_BYTES = 640, SECTION_TABLE = 256 };

static void make_object(unsigned char data[OBJECT_BYTES]) {
  memset(data, 0, OBJECT_BYTES);
  Elf64_Ehdr *header = (Elf64_Ehdr *)data;
  memcpy(header->e_ident, ELFMAG, SELFMAG);
  header->e_ident[EI_CLASS] = ELFCLASS64;
  header->e_ident[EI_DATA] = ELFDATA2LSB;
  header->e_ident[EI_VERSION] = EV_CURRENT;
  header->e_version = EV_CURRENT;
  header->e_type = ET_REL;
  header->e_machine = EM_X86_64;
  header->e_ehsize = sizeof(*header);
  header->e_shoff = SECTION_TABLE;
  header->e_shentsize = sizeof(Elf64_Shdr);
  header->e_shnum = 6;
  header->e_shstrndx = 5;
  data[64] = 0xc3; /* ret */
  memcpy(data + 72, "\0fn", 4);
  Elf64_Sym *sym = (Elf64_Sym *)(data + 80);
  sym[1].st_name = 1;
  sym[1].st_info = ELF64_ST_INFO(STB_GLOBAL, STT_FUNC);
  sym[1].st_shndx = 1;
  sym[1].st_size = 1;
  Elf64_Rela *rel = (Elf64_Rela *)(data + 128);
  rel->r_offset = 0;
  rel->r_info = ELF64_R_INFO(1, R_X86_64_PC32);
  rel->r_addend = -4;
  static const char names[] = "\0.text\0.strtab\0.symtab\0.rela.text\0.shstrtab";
  memcpy(data + 160, names, sizeof(names));
  Elf64_Shdr *sh = (Elf64_Shdr *)(data + SECTION_TABLE);
  sh[1] = (Elf64_Shdr){.sh_name = 1,
                       .sh_type = SHT_PROGBITS,
                       .sh_flags = SHF_ALLOC | SHF_EXECINSTR,
                       .sh_offset = 64,
                       .sh_size = 8,
                       .sh_addralign = 1};
  sh[2] = (Elf64_Shdr){.sh_name = 7,
                       .sh_type = SHT_STRTAB,
                       .sh_offset = 72,
                       .sh_size = 4,
                       .sh_addralign = 1};
  sh[3] = (Elf64_Shdr){.sh_name = 15,
                       .sh_type = SHT_SYMTAB,
                       .sh_offset = 80,
                       .sh_size = 2 * sizeof(Elf64_Sym),
                       .sh_link = 2,
                       .sh_info = 1,
                       .sh_entsize = sizeof(Elf64_Sym),
                       .sh_addralign = 8};
  sh[4] = (Elf64_Shdr){.sh_name = 23,
                       .sh_type = SHT_RELA,
                       .sh_offset = 128,
                       .sh_size = sizeof(Elf64_Rela),
                       .sh_link = 3,
                       .sh_info = 1,
                       .sh_entsize = sizeof(Elf64_Rela),
                       .sh_addralign = 8};
  sh[5] = (Elf64_Shdr){.sh_name = 34,
                       .sh_type = SHT_STRTAB,
                       .sh_offset = 160,
                       .sh_size = sizeof(names),
                       .sh_addralign = 1};
}

static int check_failure(const char *name, unsigned char data[OBJECT_BYTES],
                         const char *expected) {
  char error[256] = {0};
  if (nyr_elf64_verify_relocatable_bytes(data, OBJECT_BYTES, error,
                                          sizeof(error)) ||
      !strstr(error, expected)) {
    fprintf(stderr, "[elf-invariants] %s: expected '%s', got '%s'\n", name,
            expected, error);
    return 1;
  }
  return 0;
}

int main(void) {
  unsigned char object[OBJECT_BYTES];
  char error[256] = {0};
  make_object(object);
  if (!nyr_elf64_verify_relocatable_bytes(object, sizeof(object), error,
                                           sizeof(error))) {
    fprintf(stderr, "[elf-invariants] valid control rejected: %s\n", error);
    return 1;
  }
  int failures = 0;
  make_object(object);
  ((Elf64_Ehdr *)object)->e_shoff = OBJECT_BYTES;
  failures += check_failure("section table range", object, "section header table");
  make_object(object);
  ((Elf64_Shdr *)(object + SECTION_TABLE))[4].sh_name = UINT32_MAX;
  failures += check_failure("section name", object, "invalid name");
  make_object(object);
  ((Elf64_Shdr *)(object + SECTION_TABLE))[1].sh_addralign = 3;
  failures += check_failure("section alignment", object, "alignment");
  make_object(object);
  ((Elf64_Shdr *)(object + SECTION_TABLE))[3].sh_size = 47;
  failures += check_failure("symbol size", object, "partial table entry");
  make_object(object);
  ((Elf64_Sym *)(object + 80))[1].st_name = UINT32_MAX;
  failures += check_failure("symbol name", object, "entry 1 is invalid");
  make_object(object);
  ((Elf64_Sym *)(object + 80))[1].st_shndx = 7;
  failures += check_failure("symbol section", object, "entry 1 is invalid");
  make_object(object);
  ((Elf64_Shdr *)(object + SECTION_TABLE))[4].sh_info = 6;
  failures += check_failure("relocation target section", object, "relocation table");
  make_object(object);
  ((Elf64_Rela *)(object + 128))->r_offset = 9;
  failures += check_failure("relocation target offset", object, "entry 0 is invalid");
  make_object(object);
  ((Elf64_Rela *)(object + 128))->r_offset = 6;
  failures += check_failure("relocation field overrun", object, "entry 0 is invalid");
  make_object(object);
  ((Elf64_Rela *)(object + 128))->r_info = ELF64_R_INFO(3, R_X86_64_PC32);
  failures += check_failure("relocation symbol index", object, "entry 0 is invalid");
  if (failures)
    return 1;
  puts("ELF64 verifier: valid object and ten malformed cases passed");
  return 0;
}
#else
int main(void) { return 0; }
#endif
