---
layout: post
lang: ko
section: V8
title: "Issue 354502997"
description: "V8의 실험적 x64 sticky-mark-bits write barrier가 host mark bit를 반대로 검사해 old-to-young edge를 누락하고 reclaimed storage를 가리키는 strong pointer를 남긴 과정."
date: 2026-12-09 19:58:02 +0900
target: V8 Sticky Mark Bits GC
permalink: /ko/2026/12/08/chromium-issue-354502997.html
alternate_en: /2026/12/08/chromium-issue-354502997.html
alternate_ko: /ko/2026/12/08/chromium-issue-354502997.html
contents:
  - id: summary
    title: 반대로 구현된 host mark-bit test
  - id: background
    title: page flag와 sticky generation bit
  - id: root-cause
    title: marked host를 건너뛴 x64 barrier
  - id: impact
    title: reclaimed storage를 가리키는 strong edge
  - id: triggers
    title: ScriptContext element 10과 o92
  - id: patch
    title: sticky promotion capacity와 sweeping finalization
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 354502997
    url: https://issues.chromium.org/issues/354502997
  - title: JavaScript PoC
    url: https://issues.chromium.org/action/issues/354502997/attachments/58090398
  - title: reproduction build arguments
    url: https://issues.chromium.org/action/issues/354502997/attachments/58090399
  - title: Sticky generated write barrier (CL 5471675)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5471675
  - title: Sticky MinorMS 구현 (CL 5472114)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5472114
  - title: 보고 당시 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538
  - title: Sticky promotion-capacity 수정 (CL 6092871)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6092871
  - title: Sticky MinorMS sweeping 수정 (CL 6110432)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6110432
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/LICENSE
---

> [English]({{ '/2026/12/08/chromium-issue-354502997.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

본 이슈는 실험적 `v8_enable_sticky_mark_bits` build의 x64 generated write barrier가 host mark bit의 분기 조건을 반대로 적용하여 발생한다. sticky mode는 clear bit를 young으로, set bit를 old로 해석한다. marking이 꺼진 상태에서 `MacroAssembler::RecordWrite()`는 host bit가 set이면 `done`으로 분기해 generational barrier로 들어가야 할 old-to-young store를 건너뛴다. 이 build option은 `BUILD.gn`에서 default가 `false`이고, 해당 configuration은 Chrome release에 포함되지 않았다. ([x64 barrier](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/codegen/x64/macro-assembler-x64.cc#900) / [default build setting](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/BUILD.gn#433) / [이슈](https://issues.chromium.org/issues/354502997))

`OLD_TO_NEW` entry가 누락되면 young target은 MinorMS의 remembered root에서 빠진다. old-host slot이 target으로 이어지는 유일한 live path이면 MinorMS가 target을 reclaim한 뒤에도 slot에는 tagged address가 남아 dangling strong edge와 UAF가 발생한다. 후속 allocation은 같은 range를 다른 object에 재사용할 수 있다. major marking이 먼저 실행되면 stale strong edge를 통해 filler 또는 `FreeSpace` object를 reload한다.

`CL 5471675`가 반전된 host predicate를 도입했고, `CL 5472114`가 sticky MinorMS를 동작하게 만들었다. Issue 354502997은 `MacroAssembler::RecordWrite()`를 변경하지 않은 채, sticky promotion-capacity accounting을 수정한 `CL 6092871`과 sticky minor sweeping 뒤 old-space free list를 refill한 `CL 6110432`가 반영된 뒤 종료됐다. ([CL 6092871](https://chromium-review.googlesource.com/c/v8/v8/+/6092871) / [CL 6110432](https://chromium-review.googlesource.com/c/v8/v8/+/6110432))

## Background {#background}

### Default V8은 page로 generation을 구분한다

Default V8은 young object와 old object를 서로 다른 space에 할당한다. `Heap::InYoungGeneration()`은 object가 속한 `MemoryChunk`의 `FROM_PAGE`와 `TO_PAGE` flag를 읽는다. x64 generated barrier는 value page의 `kPointersToHereAreInterestingMask`와 host page의 `kPointersFromHereAreInterestingMask`를 차례로 검사하므로 old-to-young store가 record-write stub에 도달한다. ([generation test](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/heap-inl.h#293) / [default x64 barrier](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/codegen/x64/macro-assembler-x64.cc#906))

### Mark bit가 generation도 나타낸다

sticky mode에서 `Heap::sticky_space()`는 `old_space()`를 가리키고, young/old allocation은 모두 이 space를 사용한다. `Heap::InYoungGeneration()`은 page가 young allocation을 허용하는 동안 각 object의 mark bit를 읽는다. clear bit는 young object, set bit는 old object를 나타낸다. ([`sticky_space():562–565`](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/heap-inl.h#562) / [`InYoungGeneration():293–301`](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/heap-inl.h#293))

```cpp
if (v8_flags.sticky_mark_bits) {
  return !MemoryChunk::FromHeapObject(heap_object)
              ->IsOnlyOldOrMajorMarkingOn() &&
         !MarkBit::From(heap_object.address())
              .template Get<AccessMode::ATOMIC>();
}
```

이 encoding에서는 marking이 꺼져 있을 때 generated barrier의 두 mark-bit test가 generation test가 된다. marked host와 unmarked value의 조합만 local old-to-young edge다. C++ barrier는 이 조건을 그대로 검사하고 slot을 `OLD_TO_NEW` 또는 `OLD_TO_NEW_BACKGROUND`에 넣는다. ([C++ barrier contract](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/heap-write-barrier-inl.h#72) / [remembered-set insertion](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/heap.cc#7264))

```cpp
if (!HeapObjectInYoungGeneration(host_chunk, host) &&
    HeapObjectInYoungGeneration(value_chunk, value)) {
  Heap_CombinedGenerationalAndSharedBarrierSlow(host, slot.address(), value);
}
```

### MinorMS는 remembered slot에서 young object를 찾는다

MinorMS는 root를 구성할 때 `kOldGeneration`을 건너뛴다. 대신 old object가 보유한 young target은 `OLD_TO_NEW` worklist를 통해 방문한다. 각 remembered slot을 reload하고 `Heap::InYoungGeneration()`으로 확인한 뒤 sweeping 전에 target을 mark한다. ([minor root set](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/minor-mark-sweep.cc#645) / [remembered-slot marking](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/minor-mark-sweep-inl.h#82))

`StartSweepNewSpaceWithStickyBits()`는 공유 old-space page를 sweeping 대상으로 넣는다. `RawSweep()`은 marked object만 순회한다. live range 바깥의 모든 구간은 `FreeDuringSweep()`으로 전달되고, `FreeDuringSweep()`은 해당 구간을 filler 또는 `FreeSpace` object로 바꾼 뒤 sticky bit를 clear한다. ([live-object 순회](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/sweeper.cc#1054) / [free-range 처리](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/sweeper.cc#900) / [filler 생성](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/paged-spaces-inl.h#88))

## RCA {#root-cause}

### `RecordWrite()`가 old host에서 `done`으로 분기한다

`CL 5471675`는 아래의 x64 fast path를 추가했다. `CheckMarkBit()`가 실행하는 `btq`는 선택한 bit를 `CF`에 복사한다. host bit가 set이면 `carry` 조건이 성립해 `done`으로 분기한다. ([도입 당시 fast path](https://chromium.googlesource.com/v8/v8/+/d18f25d271fe0122b9a21d45685d4cab715025c8/src/codegen/x64/macro-assembler-x64.cc#890) / [`CheckMarkBit()`](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/codegen/x64/macro-assembler-x64.cc#4212))

```cpp
Label stub_call;

JumpIfMarking(&stub_call);

movq(kScratchDoubleReg, slot_address);
Register scratch0 = slot_address;
CheckMarkBit(object, kScratchRegister, scratch0, carry, &done);
CheckPageFlag(value, kScratchRegister,
              MemoryChunk::kIsInReadOnlyHeapMask,
              not_zero, &done, Label::kFar);
CheckMarkBit(value, kScratchRegister, scratch0, carry, &done);
movq(slot_address, kScratchDoubleReg);
bind(&stub_call);
```

host test의 control flow는 필요한 방향과 반대다.

| Host bit | Value bit | 필요한 동작 | Generated 동작 |
| ---: | ---: | --- | --- |
| 1 (old) | 0 (young) | `OLD_TO_NEW` 기록 | host test에서 종료 |
| 0 (young) | 0 (young) | generational barrier 불필요 | barrier stub 호출 |

optimizing x64 backend에서는 `CheckMarkBit(object, ..., carry, ool->entry())`가 marked host를 out-of-line entry로 보낸다. `OutOfLineRecordWrite::Generate()`는 value가 marked이면 `exit()`으로 분기해 barrier call을 생략한다. marked host와 unmarked value만 `CallRecordWriteStubSaveRegisters()`에 도달한다. `MacroAssembler::RecordWrite()`는 같은 조합을 첫 host test에서 `done`으로 보낸다. ([host branch](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/compiler/backend/x64/code-generator-x64.cc#1767) / [value branch와 barrier call](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/compiler/backend/x64/code-generator-x64.cc#398))

### Sparkplug context store가 이 test를 사용한다

`BaselineCompiler::VisitStaCurrentContextSlot()`은 현재 context를 load한 뒤 `StoreTaggedFieldWithWriteBarrier()`를 호출한다. x64 baseline assembler는 field store를 수행한 직후 `RecordWriteField()`를 호출하고, 이 call이 위 fast path에 도달한다. ([baseline bytecode lowering](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/baseline/baseline-compiler.cc#785) / [x64 field store](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/baseline/x64/baseline-assembler-x64-inl.h#349))

```cpp
__ StoreTaggedField(FieldOperand(target, offset), value);
__ RecordWriteField(target, offset, value, scratch,
                    SaveFPRegsMode::kIgnore);
```

marked `ScriptContext`에 새로 할당된 unmarked object를 쓰면 field store 뒤 첫 host test에서 `done`으로 분기한다. 이 edge의 entry는 `OLD_TO_NEW`에 들어가지 않는다. 다른 root가 target을 mark하지 않으면 bit가 clear로 남고, sweeper는 이 object를 dead interval로 취급해 같은 address에 filler를 작성하며, context slot은 바뀌지 않는다.

## Impact analysis {#impact}

### 누락된 remembered slot이 reclaimed storage를 가리키는 strong pointer를 남긴다

marking이 꺼진 상태에서 이 `MacroAssembler::RecordWrite()` 경로를 사용하는 direct old-to-young tagged-field store는 `OLD_TO_NEW` entry를 누락할 수 있다. old-host slot이 target으로 이어지는 유일한 live path일 경우 MinorMS는 기록되지 않은 target을 방문하지 않는다. 후속하는 `FreeInternal()`은 swept interval을 넘겨받는다. old host에는 target의 tagged address가 그대로 남아 있다. non-executable old-space page에서는 `FreeInternal()`이 `WritableFreeSpace` 위에 filler를 설치한 뒤 range를 free list로 전달한다. ([`FreeInternal():99–103`](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/paged-spaces-inl.h#99))

```cpp
WritableFreeSpace free_space =
    WritableFreeSpace::ForNonExecutableMemory(start, size_in_bytes);
heap()->CreateFillerObjectAtBackground(free_space);
wasted = free_list_->Free(
    free_space, during_sweep ? kDoNotLinkCategory : kLinkCategory);
```

stale slot을 읽기 전에 allocator가 swept range를 재사용하면 host field는 replacement object를 가리킨다.

### Major marking은 object body를 방문하기 전에 filler를 검사한다

`ProcessStrongHeapObject()`는 reload한 object를 enqueue하거나 slot을 기록하기 전에 검사한다. ([`ProcessStrongHeapObject():67–79`](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/marking-visitor-inl.h#67))

```cpp
if (V8_UNLIKELY(!MemoryChunk::FromHeapObject(heap_object)->IsMarking() &&
                IsFreeSpaceOrFiller(
                    heap_object, ObjectVisitorWithCageBases::cage_base()))) {
  heap_->isolate()->PushStackTraceAndDie(
      reinterpret_cast<void*>(host->map().ptr()),
      reinterpret_cast<void*>(host->address()),
      reinterpret_cast<void*>(slot.address()),
      reinterpret_cast<void*>(MemoryChunkMetadata::FromHeapObject(heap_object)
                                  ->owner()
                                  ->identity()));
}
MarkObject(host, heap_object, target_worklist.value());
concrete_visitor()->RecordSlot(host, slot, heap_object);
```

첫 branch는 marking에 참여하지 않는 page의 filler를 처리한다. page가 marking 중이면 `MarkObject()`까지 진행한다. filler가 marking worklist에 들어가면 `ConcurrentMarking::RunMajor()`가 `visitor.Visit()` 전에 `IsFreeSpaceOrFillerMap()`을 검사한다. ([worklist consumer](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/heap/concurrent-marking.cc#342))

## Trigger mechanics {#triggers}

`v8_enable_sticky_mark_bits=true`와 `--jit-fuzzing` 조건에서 PoC는 `f16()`을 반복해 asynchronous GC를 요청하고 Promise reaction과 새 closure를 열 번 참조하는 object를 할당한다. 네 개의 100-iteration loop가 allocation pressure를 만든다. 마지막 loop에서 Maglev OSR에 진입한 top-level code는 늦게 실행되는 `o92` assignment 전에 deopt되어 Sparkplug로 돌아온다. ([JavaScript PoC](https://issues.chromium.org/action/issues/354502997/attachments/58090398) / [build arguments](https://issues.chromium.org/action/issues/354502997/attachments/58090399))

```js
function f16(a17, a18, a19, a20) {
  const v24 = gc({execution: "async"});
  const v25 = v24.finally();
  v25.catch();

  function f33() {}
  const o34 = {
    7: f33, h: f33, 3542: f33, 1865: f33, g: f33,
    d: f33, __proto__: f33, b: f33, 13: f33, a: f33,
  };
  return o34;
}

// Four 100-iteration f16/f35 loops execute before this point.
const o92 = {maxByteLength: 1699};
new ArrayBuffer(11, o92);
f16(96, 230, 2147483649, -65535);
f35(96, 2147483649, 9007199254740991, 230);
```

보고된 stack에서 `Context`는 `ptr2`에 있고 slot은 `ptr3 = ptr2 + 0x30`에 있다. pointer compression 환경에서 `Context::SizeFor(length)`은 `8 + 4 * length`이므로 52-byte object에는 element가 11개 있으며 element 10은 offset 48에서 시작한다. extended `ScriptContext`는 element 0부터 2까지를 `scope_info`, `previous`, extension에 쓰고, 그 뒤에 lexical `const` binding 여덟 개를 둔다. element 10이 `o92`다. ([`Context` size와 offset](https://chromium.googlesource.com/v8/v8/+/810a6a367985abe28c3117a4920a442339203538/src/objects/contexts.h#492))

top-level bytecode는 `StaCurrentContextSlot [10]`으로 `o92`를 저장한다. Sparkplug는 marked `ScriptContext`에 pointer를 쓴 뒤 반전된 host test에서 remembered-set entry를 누락한다. 대기 중인 GC work가 sticky MinorMS를 실행해 `o92`를 sweep하고, 이어지는 major-marking pass가 element 10을 reload한다.

## Patch analysis {#patch}

### CL 6092871은 sticky promotion capacity를 계산한다

기존 `CanPromoteYoungAndExpandOldGeneration()`은 `new_space() == nullptr`이면 `new_lo_space()`도 null이라고 전제한 뒤 요청된 `size`만 `CanExpandOldGeneration()`에 전달했다. sticky mode에는 일반 `new_space()`가 없지만 `new_lo_space_`는 유지될 수 있다. ([CL 6092871 diff](https://chromium.googlesource.com/v8/v8/+/4f82b28536b7220031edbcd8cd33cf84d4652cb1^!/src/heap/heap.cc))

```cpp
if (v8_flags.sticky_mark_bits) {
  DCHECK_NULL(new_space());
  size_t new_space_capacity =
      sticky_space()->Capacity() - sticky_space()->young_objects_size();
  size_t new_lo_space_capacity = new_lo_space_ ? new_lo_space_->Size() : 0;
  return CanExpandOldGeneration(size + new_space_capacity +
                                new_lo_space_capacity);
}
```

새 branch는 `size`, `sticky_space()->Capacity() - sticky_space()->young_objects_size()`, `new_lo_space_->Size()`를 `CanExpandOldGeneration()`에 전달한다. `new_lo_space_`가 없으면 마지막 값은 0이다. ([`CanPromoteYoungAndExpandOldGeneration():432–439`](https://chromium.googlesource.com/v8/v8/+/4f82b28536b7220031edbcd8cd33cf84d4652cb1/src/heap/heap.cc#432))

### CL 6110432는 sticky MinorMS 뒤 old-space free list를 refill한다

`Heap::EnsureSweepingCompleted()`는 이미 `Sweeper::EnsureMajorCompleted()`를 호출해 진행 중인 minor sweeping까지 끝냈지만, 이전 코드는 major sweeping이 진행 중이었던 경우에만 `old_space()`를 refill했다. sticky MinorMS는 old-space page를 sweep하므로 완료된 page가 swept-page queue에 남았다. ([이슈](https://issues.chromium.org/issues/354502997) / [CL 6110432 diff](https://chromium.googlesource.com/v8/v8/+/da4e529cfddb93e7166666c447a94d173e1e682f^!/src/heap/heap.cc) / [`EnsureMajorCompleted():826–841`](https://chromium.googlesource.com/v8/v8/+/da4e529cfddb93e7166666c447a94d173e1e682f/src/heap/sweeper.cc#826))

```cpp
} else if (v8_flags.sticky_mark_bits) {
  // With sticky markbits there is no separate young gen. Minor sweeping
  // will thus sweep pages in old space, so old space freelist should be
  // refilled.
  DCHECK(was_minor_sweeping_in_progress);
  old_space()->RefillFreeList();
}
```

새 branch는 minor sweeping 뒤 `old_space()->RefillFreeList()`를 호출한다. `PagedSpaceBase::RefillFreeList()`는 `GetAllSweptPagesSafe()`로 완료된 page를 꺼내 allocated-byte accounting을 갱신하고, 다음 sweep 전에 각 page의 free-list category를 다시 연결한다. ([`EnsureSweepingCompleted():7297–7303`](https://chromium.googlesource.com/v8/v8/+/da4e529cfddb93e7166666c447a94d173e1e682f/src/heap/heap.cc#7297) / [`RefillFreeList():561–571`](https://chromium.googlesource.com/v8/v8/+/da4e529cfddb93e7166666c447a94d173e1e682f/src/heap/paged-spaces.cc#561))

두 CL 모두 `MacroAssembler::RecordWrite()`를 수정하지 않는다. 두 CL은 이슈에서 추적한 sticky-GC failure를 각각 해결했고, `CL 6110432` 이후 PoC가 재현되지 않았다. host test는 `CheckMarkBit(object, ..., carry, &done)`를 그대로 사용한다. 이 조건을 `not_carry`로 바꾸면 generational test가 바로잡힌다. clear young host는 `done`으로 분기하고, bit가 set인 old host는 value test까지 진행한다. ([변경되지 않은 host test](https://chromium.googlesource.com/v8/v8/+/da4e529cfddb93e7166666c447a94d173e1e682f/src/codegen/x64/macro-assembler-x64.cc#962))

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2024-07-21 | [보고](https://issues.chromium.org/issues/354502997#comment1) |
| 2024-12-16 | [`CL 6092871` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/6092871) |
| 2024-12-19 | [`CL 6110432` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/6110432) |
