---
layout: post
title: 소개
description: 2rr0r4o3와 이 사이트에 기록한 취약점 연구 소개.
lang: ko
permalink: /about/ko/
alternate_en: /about/
alternate_ko: /about/ko/
contents:
  - id: reports
    title: 취약점 제보
  - id: experience
    title: 경력
  - id: talks-patents-publications
    title: "발표, 특허 및 논문"
  - id: skills
    title: 기술
  - id: other
    title: 기타
---
> [English]({{ '/about/' | relative_url }}){: hreflang="en" lang="en"}

- **위치**: 서울 (풀타임 원격 근무 가능)
- **연락처**: @2rr0r4o3 (Twitter / Discord)
- **연구 분야**: V8 및 Linux 커널

## 취약점 제보 {#reports}

### Chromium {#chromium}

- **[Issue 411802156]({{ '/ko/2026/12/09/chromium-issue-411802156.html' | relative_url }})**
  - Turbolev의 `ThrowingScope`가 frame state에 남은 `Identity`의 `Tagged` representation을 untagged `Int32` 입력의 `OpIndex`에 연결해 `InsertTaggingForPhis()`가 catch-edge retagging을 생략했다. Release에서는 tagged store/load bridge가 제어된 `Word32`를 다시 읽고 pointer-compression cage base를 더해 선택한 4-byte 정렬 cage offset을 가리키는 `HeapObject` reference를 형성했다.
- **[Issue 398431403]({{ '/ko/2026/12/09/chromium-issue-398431403.html' | relative_url }})**
  - TurboFan의 `Typer::Visitor::ObjectIsArrayBufferView()`는 `TypedArray`에, `OtherObject`와 겹치지 않는 non-`TypedArray` 타입을 합친 union에 잘못된 singleton `false`를 부여했다. 이어 `ConstantFoldingReducer`가 lowered `ObjectIsArrayBufferView` node를 `false` constant로 바꾸면서 실제 값이 `TypedArray`여도 `ArrayBuffer.isView()`를 `false`로 Constant folding했다.
- **[Issue 376818204]({{ '/ko/2026/12/13/chromium-issue-376818204.html' | relative_url }})**
  - TurboFan이 String wrapper의 `super.length` load를 처리할 때 `JSNativeContextSpecialization::BuildPropertyLoad()`는 map 검사를 거친 `lookup_start_object` 대신 map 검사를 거치지 않은 `receiver`를 `StringWrapperLength`에 넘겼다. 이 operator는 `JSPrimitiveWrapper`가 아닌 객체에서 고정 offset load를 검사 없이 수행해 객체 경계 밖을 읽거나 잘못된 layout으로 field를 읽었다.
- **[Issue 357496257]({{ '/ko/2026/12/09/chromium-issue-357496257.html' | relative_url }})**
  - Maglev는 Smi로 정확히 표현되는 `Float64Constant`를 fast `JSArray::length`에 `HeapNumber`로 저장했다. `UnsafeSmiUntag`가 `SmiToInt32()`의 1-bit 산술 우시프트로 압축된 `HeapNumber` pointer를 Smi로 untag했고 keyed access는 그 결과를 unsigned array bound로 사용해 실제 backing store 밖을 읽거나 썼다.
- **[Issue 349788229]({{ '/ko/2026/12/07/chromium-issue-349788229.html' | relative_url }})**
  - Mark-Compact GC는 incremental marking 시점의 weak-slot classification을 유지한 채 atomic pause 전 mutator rewrite 이후 바뀐 target을 다시 읽었다. 그 결과 `undefined_map` 같은 live Read-Only target을 가리키는 weak reference를 지우거나 unmarked non-`Map`을 unchecked `Cast<Map>()`을 거쳐 `SpecialClearMapSlot()`에 전달했다.
- **[Issue 339759428]({{ '/ko/2026/12/04/chromium-issue-339759428.html' | relative_url }})**
  - Maglev의 `CreateRegExpLiteral`에 `CanThrow()`와 `DefineLazyDeoptPoint()`가 없어 `MaglevSafepointTable::FindEntry()`가 `trampoline_pc=-1`인 default entry를 반환했다. `ActivationsFinder`가 이 값을 소비해 저장된 return PC를 `instruction_start() - 1`로 덮어써 instruction body 1 byte 앞에서 명령어 디코딩이 시작되게 했다.
- 그 외 비공개 제보

### Linux 커널 {#linux-kernel}

- **CVE-2022-50838**
  - `sk_stream_kill_queues()`가 `sk_error_queue`를 비우지 않아 TCP socket leak이 발생했다.
- **CVE-2022-50550**
  - `add_disk()` 실패 경로의 `blkcg_exit_disk()`에서 `rq_qos_exit()`가 빠져 `blk-iolatency` memory leak이 발생했다.
- 그 외 비공개 제보

## 경력 {#experience}

- **고려대학교 S2Lab 석사과정** (2025년 9월 – 현재)
- **UNIST/고려대학교 S2Lab 연구원** (2024년 3월 – 2025년 8월)
- **KITRI Best of the Best (BoB) 12기 취약점분석트랙 수료** (2023년 7월 – 2024년 3월)

## 발표, 특허 및 논문 {#talks-patents-publications}

- **SK Shieldus EQST** (강사, 2025년 8월)
- **.HACK Conference 2025** (발표자, 서울, 2025년 4월)
- **특허 출원 KR 10-2024-0177227** (발명자, 2024년 12월)
- **KIISC CISC-W 2023** (공동 저자, 2023년 12월)

## 기술 {#skills}

- **대상**: V8, Linux kernel
- **언어**: C/C++, Rust, Python, JavaScript, x86-64/ARM64 assembly
- **도구**: GDB, QEMU/KVM, KCSAN, ASan

## 기타 {#other}

- **워게임**: [dreamhack.io](https://dreamhack.io) 전체 최고 순위 7위, Pwnable Level 10 First Blood 2회
- **KUCIS**: 전국 대학 정보보호 동아리 연합회 회장 (2022년), KISIA 공로상
