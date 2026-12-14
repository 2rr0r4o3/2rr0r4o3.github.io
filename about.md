---
layout: post
title: About me
description: About 2rr0r4o3 and the vulnerability research documented on this site.
lang: en
permalink: /about/
alternate_en: /about/
alternate_ko: /about/ko/
contents:
  - id: reports
    title: Reports
  - id: experience
    title: Experience
  - id: talks-patents-publications
    title: "Talks, Patents & Publications"
  - id: skills
    title: Skills
  - id: other
    title: Other
---
> [한국어]({{ '/about/ko/' | relative_url }}){: hreflang="ko" lang="ko"}

- **Location**: Seoul, South Korea (open to full-time remote)
- **Contact**: @2rr0r4o3 (Twitter / Discord)
- **Interest**: V8 and Linux kernel

## Reports {#reports}

### Chromium {#chromium}

- **[Issue 411802156]({{ '/2026/12/09/chromium-issue-411802156.html' | relative_url }})**
  - In Turbolev, `ThrowingScope` associated the `Tagged` representation of an `Identity` retained in the frame state with the `OpIndex` of its untagged `Int32` input, so `InsertTaggingForPhis()` omitted catch-edge retagging. In Release, the tagged store/load bridge reloaded the controlled `Word32`, added the pointer-compression cage base, and formed a `HeapObject` reference to a chosen 4-byte-aligned cage offset.
- **[Issue 398431403]({{ '/2026/12/09/chromium-issue-398431403.html' | relative_url }})**
  - TurboFan's `Typer::Visitor::ObjectIsArrayBufferView()` assigned an unsound singleton `false` to a union of `TypedArray` and a non-`TypedArray` type disjoint from `OtherObject`. `ConstantFoldingReducer` then folded the lowered `ObjectIsArrayBufferView` node for `ArrayBuffer.isView()` to `false` even when the runtime value was a `TypedArray`.
- **[Issue 376818204]({{ '/2026/12/13/chromium-issue-376818204.html' | relative_url }})**
  - On String-wrapper `super.length` loads in TurboFan, `JSNativeContextSpecialization::BuildPropertyLoad()` passed the unchecked `receiver` rather than the map-checked `lookup_start_object` to `StringWrapperLength`. The operator performed unchecked fixed-offset loads from a non-`JSPrimitiveWrapper`, reading beyond the object boundary or interpreting fields under the wrong layout.
- **[Issue 357496257]({{ '/2026/12/09/chromium-issue-357496257.html' | relative_url }})**
  - Maglev stored a Smi-exact `Float64Constant` as a `HeapNumber` in fast `JSArray::length`. `UnsafeSmiUntag` applied `SmiToInt32()`'s one-bit arithmetic right shift to the compressed `HeapNumber` pointer; keyed access used the result as an unsigned array bound and read or wrote beyond the actual backing store.
- **[Issue 349788229]({{ '/2026/12/07/chromium-issue-349788229.html' | relative_url }})**
  - Mark-Compact GC preserved the weak-slot classification from incremental marking and reused it when reloading the slot after a mutator rewrite before the atomic pause. It then cleared a weak reference to a live Read-Only target such as `undefined_map` or passed an unmarked non-`Map` through unchecked `Cast<Map>()` to `SpecialClearMapSlot()`.
- **[Issue 339759428]({{ '/2026/12/04/chromium-issue-339759428.html' | relative_url }})**
  - Maglev's `CreateRegExpLiteral` lacked `CanThrow()` and `DefineLazyDeoptPoint()`, so `MaglevSafepointTable::FindEntry()` returned the default entry with `trampoline_pc=-1`. `ActivationsFinder` consumed that value and overwrote the saved return PC with `instruction_start() - 1`; instruction decoding then began one byte before the instruction body.
- Additional restricted reports

### Linux kernel {#linux-kernel}

- **CVE-2022-50838**
  - `sk_stream_kill_queues()` did not purge `sk_error_queue`, causing a TCP socket leak.
- **CVE-2022-50550**
  - `blkcg_exit_disk()` omitted `rq_qos_exit()` on the `add_disk()` failure path, causing a `blk-iolatency` memory leak.
- Additional restricted reports

## Experience {#experience}

- **Graduate Student, S2 Lab, Korea University** (Sep 2025 – Present)
- **Researcher, S2 Lab, UNIST/Korea University** (Mar 2024 – Aug 2025)
- **Best of the Best (BoB) 12th Vulnerability analysis track, KITRI** (Jul 2023 – Mar 2024)

## Talks, Patents & Publications {#talks-patents-publications}

- **SK Shieldus EQST** (instructor, Aug 2025)
- **.HACK Conference 2025** (presenter, Seoul, Apr 2025)
- **Patent Application KR 10-2024-0177227** (inventor, Dec 2024)
- **KIISC CISC-W 2023** (co-author, Dec 2023)

## Skills {#skills}

- **Targets**: V8, Linux kernel
- **Languages**: C/C++, Rust, Python, JavaScript, x86-64/ARM64 assembly
- **Tools**: GDB, QEMU/KVM, KCSAN, ASan

## Other {#other}

- **Wargame**: Peak rank #7 overall and 2 Pwnable Level 10 First Bloods on [dreamhack.io](https://dreamhack.io)
- **KUCIS**: President of the national university security club association (2022); KISIA Meritorious Service Award
