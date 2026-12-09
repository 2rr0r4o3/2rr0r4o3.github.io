---
layout: post
lang: ko
title: "Issue 411802156"
description: "Maglev Identity가 남아 Turbolev이 Word32 exception value를 Tagged로 기록하고 catch edge의 retagging을 생략한 과정."
date: 2026-12-09 00:00:00 +0900
target: V8 Turbolev
permalink: /ko/2026/12/09/chromium-issue-411802156.html
alternate_en: /2026/12/09/chromium-issue-411802156.html
alternate_ko: /ko/2026/12/09/chromium-issue-411802156.html
contents:
  - id: summary
    title: Tagged로 기록된 Word32 exception value
  - id: background
    title: Turbolev catch edge에서 value retagging
  - id: root-cause
    title: frame-state cleanup 뒤까지 남은 Identity
  - id: impact
    title: tagged store가 Word32를 compressed heap reference로 바꾸는 과정
  - id: triggers
    title: exception frame을 만드는 두 trigger
  - id: patch
    title: representation handoff 전에 Identity unwrapping
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 411802156
    url: https://issues.chromium.org/issues/411802156
  - title: 최초 ClusterFuzz testcase
    url: https://clusterfuzz.com/download?testcase_id=4789736853929984
  - title: regression 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8
  - title: Input-location allocation 지연 regression (CL 6338545)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6338545
  - title: Turbolev default-false flag 변경 (CL 6375323)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6375323
  - title: fix 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce
  - title: V8 main fix와 regression test (CL 6573553)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6573553
  - title: Maglev invariant 후속 변경 (CL 6578316)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6578316
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/LICENSE
---

> [English]({{ '/2026/12/09/chromium-issue-411802156.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 Turbolev이 Maglev lazy-deopt frame state로 exception phi를 만드는 과정에서 발생한다. frame state에 남은 Maglev `Identity`는 untagged `Int32` input과 같은 Turboshaft `OpIndex`에 매핑되지만, `ThrowingScope`는 wrapper의 `Tagged` representation을 기록했다. `InsertTaggingForPhis()`는 `ConvertInt32ToNumber()`를 건너뛰고 `Word32` operation을 `Tagged` exception phi에 바로 넘겼다. ([취약한 `ThrowingScope`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#5854) / [`Identity` mapping](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#4711) / [Exception-phi retagging](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#762))

pointer compression을 켠 x64 Release에서 Turbolev을 사용하면 JavaScript bitwise conversion으로 malformed tagged value의 32-bit payload를 모두 제어할 수 있다. tagged-field store는 이 bit pattern을 그대로 저장하고, 뒤이은 tagged load는 pointer-compression cage base를 더한다. `1 mod 4`인 payload는 cage 안에서 선택한 strong heap reference가 되며, 같은 map을 가진 target에서는 fixed-offset tagged read와 Smi로 제한된 4-byte write가 가능하다. V8 triager는 이 상태를 V8 sandbox 내부 arbitrary read와 likely write로 평가했다. ([Tagged-field store](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#3034) / [x64 tagged store와 load](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/codegen/x64/macro-assembler-x64.cc#359) / [vendor impact 평가](https://issues.chromium.org/issues/411802156))

`CL 6338545`는 `MaglevPhiRepresentationSelector`에서 frame-state `Identity` cleanup을 제거하고 그 작업을 Turbolev이 실행하지 않는 Maglev live-range pass로 미루면서 결함을 도입했다. `CL 6573553`은 `ThrowingScope`가 node를 매핑하고 representation을 기록하기 전에 모든 `Identity`를 벗기도록 handoff를 수정했다. ([Regression](https://chromium-review.googlesource.com/c/v8/v8/+/6338545) / [Fix](https://chromium-review.googlesource.com/c/v8/v8/+/6573553))

## Background {#background}

### Exception phi는 lazy-deopt frame의 값을 소비한다

Maglev exception phi에는 일반 predecessor가 없다. throwing node의 lazy-deopt frame이 interpreter register 값을 공급하며, 이 값은 `Int32`, `Uint32`, `Float64`, `IntPtr` representation일 수 있다. phi 자체는 `Tagged`다. Turbolev은 catch에서 live인 register마다 tagged `Variable`을 만들고, 각 throwing predecessor에서 source representation을 기록한다. ([regression 전 exception-phi flow](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/compiler/turboshaft/maglev-graph-building-phase.cc#723) / [Tagged catch variable](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/compiler/turboshaft/maglev-graph-building-phase.cc#5722))

catch block에서 `InsertTaggingForPhis()`는 기록된 representation에 맞는 conversion을 고른다. `kTagged`는 operation을 그대로 통과시키고, `kInt32`는 `ConvertInt32ToNumber()`를 생성한다. 변환한 `Variable` 값이 tagged catch phi의 input이 된다.

```cpp
switch (maglev_representations_[ts_idx]) {
  case maglev::ValueRepresentation::kTagged:
    // Already tagged, nothing to do.
    break;
  case maglev::ValueRepresentation::kInt32:
    __ SetVariable(var, __ ConvertInt32ToNumber(V<Word32>::Cast(ts_idx)));
    break;
  case maglev::ValueRepresentation::kUint32:
    __ SetVariable(var, __ ConvertUint32ToNumber(V<Word32>::Cast(ts_idx)));
    break;
  case maglev::ValueRepresentation::kFloat64:
    __ SetVariable(
        var,
        Float64ToTagged(
            V<Float64>::Cast(ts_idx),
            maglev::Float64ToTagged::ConversionMode::kCanonicalizeSmi));
    break;
  case maglev::ValueRepresentation::kHoleyFloat64:
    __ SetVariable(
        var, HoleyFloat64ToTagged(V<Float64>::Cast(ts_idx),
                                  maglev::HoleyFloat64ToTagged::
                                      ConversionMode::kCanonicalizeSmi));
    break;
  case maglev::ValueRepresentation::kIntPtr:
    __ SetVariable(var,
                   __ ConvertIntPtrToNumber(V<WordPtr>::Cast(ts_idx)));
}
```

이 conversion은 `ts_idx`에 매핑된 node와 함께 저장된 representation이 같은 값을 가리킬 때만 올바르다.

### Phi untagging은 frame state에서 `Identity`를 제거했다

`MaglevPhiRepresentationSelector`는 phi를 untagged representation으로 바꾼 뒤 불필요해진 untagging conversion을 `Identity`로 교체할 수 있다. regression 전 node visitor는 eager-deopt와 lazy-deopt metadata에 모두 `BypassIdentities()`를 호출했다. `DeepForEachInputRemovingIdentities()`는 Turbolev이 frame state를 읽기 전에 그 안의 `ValueNode*`를 갱신했다. ([selector cleanup](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/maglev/maglev-phi-representation-selector.h#116) / [`BypassIdentities()`](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/maglev/maglev-phi-representation-selector.cc#1106))

```cpp
if (node->properties().can_eager_deopt()) {
  BypassIdentities(node->eager_deopt_info());
}
if (node->properties().can_lazy_deopt()) {
  BypassIdentities(node->lazy_deopt_info());
}
```

따라서 frame state에는 untagged input node 자체가 들어 있었다. `ThrowingScope`는 이 node를 매핑하고 `kInt32`를 기록했으며, catch-edge retagging은 `ConvertInt32ToNumber()`를 선택했다.

## RCA {#root-cause}

### `CL 6338545`는 cleanup을 Maglev pre-regalloc으로 옮겼다

`CL 6338545`는 `InputLocation` allocation을 live-range marking 시점까지 미뤘다. 새 `DeoptInfoVisitor::VisitSingleFrame()`은 mutable frame state를 순회하면서 `Identity`를 벗긴다. `LiveRangeAndNextUseProcessor::MarkCheckpointNodes()`는 `ForEachInput()`을 거쳐 이 visitor를 호출한다. 같은 CL은 `MaglevPhiRepresentationSelector`에 있던 기존 호출을 삭제했다. ([`DeoptInfoVisitor`](https://chromium.googlesource.com/v8/v8/+/24bf2aef05ec4b930feecc195874de204185f647/src/maglev/maglev-deopt-frame-visitor.h#54) / [`MarkCheckpointNodes()`](https://chromium.googlesource.com/v8/v8/+/24bf2aef05ec4b930feecc195874de204185f647/src/maglev/maglev-pre-regalloc-codegen-processors.h#347) / [`CL 6338545` diff](https://chromium-review.googlesource.com/c/v8/v8/+/6338545))

```cpp
auto updated_f = [&](ValueNodeT node) {
  DCHECK(!node->template Is<VirtualObject>());
  if (node->template Is<Identity>()) {
    node = node->input(0).node();
  }
  if (auto alloc = node->template TryCast<InlinedAllocation>()) {
    VirtualObject* vobject = virtual_objects_.FindAllocatedWith(alloc);
    if (vobject && alloc->HasBeenAnalysed() && alloc->HasBeenElided()) {
      return vobject->ForEachNestedRuntimeInput(virtual_objects_, f);
    }
  }
  f(node);
};
```

일반 Maglev는 register allocation 전에 `LiveRangeAndNextUseProcessor`를 실행한다. Turbolev은 phi untagging, use marking, dead-node sweeping을 마친 뒤 Maglev graph를 곧바로 Turboshaft로 변환한다. frame state를 갱신하는 consumer가 Maglev pre-regalloc로 옮겨졌지만, Turbolev은 이 단계에 도달하지 않는다. 따라서 lazy-deopt frame에 `Identity`가 남을 수 있다. ([Maglev pre-regalloc pipeline](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-compiler.cc#215) / [Turbolev optimization pipeline](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#6213))

### Wrapper와 input이 같은 `OpIndex`를 공유한다

Turbolev은 Maglev `Identity`에 대응하는 operation을 만들지 않는다. `Process(Identity)`는 이 node를 input의 기존 `OpIndex`에 매핑한다. ([`Process(Identity)`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#4711))

```cpp
maglev::ProcessResult Process(maglev::Identity* node,
                              const maglev::ProcessingState&) {
  SetMap(node, Map(node->input(0)));
  return maglev::ProcessResult::kContinue;
}
```

이후 `ThrowingScope`는 `CompactInterpreterFrameState`에서 wrapper를 꺼내 underlying operation에 매핑하고, wrapper의 `value_representation()`을 기록한다. ([취약한 `ThrowingScope`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#5854))

```cpp
const maglev::ValueNode* maglev_value =
    compact_frame->GetValueOf(owner, maglev_unit);
DCHECK_NOT_NULL(maglev_value);

if (const maglev::VirtualObject* vobj =
        maglev_value->TryCast<maglev::VirtualObject>()) {
  maglev_value = vobj->allocation();
}

V<Any> ts_value = builder_.Map(maglev_value);
__ SetVariable(var, ts_value);
builder_.RecordRepresentation(ts_value,
                              maglev_value->value_representation());
```

`Identity::kProperties`는 `OpProperties::Pure()`다. representation bit는 0으로 남고, `ValueRepresentation` enum에서 `kTagged` 값도 0이다. 따라서 input operation이 `Word32`를 생성해도 wrapper는 `kTagged`를 반환한다. ([`ValueRepresentation`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-ir.h#608) / [`Identity`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-ir.h#3001))

`RecordRepresentation()`은 underlying `OpIndex`에 `kTagged`를 연결한다. `InsertTaggingForPhis()`는 no-op branch를 타지만, `IterCatchHandlerPhis()`는 destination `Variable`을 `RegisterRepresentation::Tagged()`로 선언해 두었다. Variable merging은 `Word32` operation을 input으로 받는 `Phi(...)[Tagged]`를 만든다.

## Impact analysis {#impact}

### Tagged store는 raw `Word32`를 그대로 저장한다

`b >>= 0.0`을 쓰면 numeric parameter로 임의의 32-bit result를 선택할 수 있다. catch를 `return b`로 바꾸면 다른 numeric conversion 없이 malformed phi를 밖으로 내보낸다. `Process(Return)`은 `Map(node->value_input())`을 그대로 `Return`에 넘긴다. target payload가 `raw`이면 producer argument로 `(raw | 0) - 2`를 넘긴다. ([fix regression producer](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/test/mjsunit/turbolev/regress-411802156.js) / [직접 `Return`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#4650))

x64에서 `RegisterRepresentation::Tagged()`는 uncompressed tagged value를 뜻한다. 이 값을 object로 바로 쓰면 zero-extended `Word32`를 4 GB 아래의 address로 취급한다. sandbox initialization은 Smi-to-pointer confusion을 막기 위해 이 범위를 guard로 예약하려 한다. store/load bridge는 low address를 역참조하지 않고 low 32 bits를 cage-relative reference로 바꾼다. ([x64 tagged register representation](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/backend/x64/instruction-selector-x64.cc#833) / [Low-4-GB guard 예약](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/sandbox/sandbox.cc#247))

```js
function box(v) { return {v: v}; }
function unbox(o) { return o.v; }
function loadX(o) { return o.x; }
function storeX(o, v) { o.x = v; }
```

Smi와 object input으로 `box()`를 warm-up하면 `v`가 tagged field로 일반화된다. argument assignment는 `MemoryRepresentation::AnyTagged()`를 쓰는 `StoreTaggedFieldWithWriteBarrier`다. receiver가 현재 young allocation에 속하므로 `MemoryOptimizationReducer`가 barrier를 `kNoWriteBarrier`로 바꾸고, 최종 `MacroAssembler::StoreTaggedField()`는 argument의 low 32 bits를 `movl`로 기록한다. ([Tagged-field store translation](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#3042) / [Fresh-allocation barrier 제거](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/memory-optimization-reducer.h#140) / [x64 tagged store](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/codegen/x64/macro-assembler-x64.cc#359))

`unbox()`는 field를 `AnyTagged`로 읽는다. x64 selector는 `kX64MovqDecompressTagged`를 선택하며, 이 instruction은 `movl`을 실행한 뒤 `kPtrComprCageBaseRegister`를 더한다. ([Tagged-field load translation](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#2925) / [x64 tagged-load selection](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/backend/x64/instruction-selector-x64.cc#869) / [x64 tagged decompression](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/codegen/x64/macro-assembler-x64.cc#395))

| 저장된 `Word32` | reload한 tagged value | 첫 object-consumer 동작 |
| --- | --- | --- |
| `raw & 1 == 0` | 값이 `int32(raw) >> 1`인 Smi | 잘못된 정수를 사용한다 |
| `raw & 3 == 1` | `cage_base + uint32(raw)`의 strong reference | `cage_base + uint32(raw) - 1`에서 map을 읽는다 |
| `raw & 3 == 3` | weak-tag bit pattern | non-canonical JavaScript value로 strong-object consumer에 들어간다 |

### Map-checked load와 store가 forged reference를 소비한다

`01`인 경우 32-bit producer가 V8 cage 안의 4-byte-aligned address를 고른다. monomorphic property access는 먼저 Smi를 거르고 receiver를 `HeapObject`로 cast한 뒤 `CheckMaps()`를 호출한다. machine lowering은 expected map과 비교하기 전에 `LoadMapField()`로 map을 읽는다. 선택한 target이 이 map을 가지면 `LoadTaggedField()`가 compiled property offset을 읽는다. ([Turbolev `CheckMaps()`](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#2362) / [Machine-level map load](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/machine-lowering-reducer-inl.h#2918) / [Tagged property load](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#2925))

pointer compression을 적용하면 field가 하나인 target은 16-byte `JSObject`다. 12-byte header 뒤 offset `0xc`에 4-byte in-object property가 놓인다. `kHeapObjectTag`가 1이므로 map check를 통과한 `LoadTaggedField()`는 `cage_base + uint32(raw) + 0xb`에서 fixed-offset in-cage read를 수행한다. ([Pointer-compressed tagged size](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/common/globals.h#526) / [Heap-object tag](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/include/v8-internal.h#72) / [`JSObject` header size](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/include/v8-internal.h#865))

같은 map check 뒤 Smi-only store feedback은 `StoreTaggedField()`를 선택한다. `StoreTaggedField()`는 `cage_base + uint32(raw) + 0xb`에 even Smi encoding으로 제한된 4-byte value를 쓴다. ([Tagged property store](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#3034) / [x64 tagged store](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/codegen/x64/macro-assembler-x64.cc#359))

### Shipped configuration에서의 reachability

source code로 확인한 영향 범위는 V8 main `#99154`부터 `#100412`까지며, `#100413`에 fix가 들어갔다. `--turbolev`는 계속 default-false였고, 이슈에는 해당 compiler가 Chrome에 shipping되지 않았다고 적혀 있다. representation mismatch는 Turbolev을 명시적으로 켠 V8 build에서 도달할 수 있었으며, 출시된 Chrome configuration은 이 compiler path를 사용하지 않았다. ([이슈 기록](https://issues.chromium.org/issues/411802156) / [Default-false flag](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/flags/flag-definitions.h#1595) / [Turbolev pipeline 선택](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/pipeline.cc#779))

## Trigger mechanics {#triggers}

### 최초 async-generator testcase

ClusterFuzz attachment는 `a4` argument가 `undefined`인 async generator를 만든다. generator 안에서 `a4 >>= 0.0`은 untagged `Int32` 0을 만들고, 이어지는 `a4()` call은 그 값이 lazy-deopt frame에 live인 동안 throw한다. async generator의 exception path는 이 register를 exception phi로 넘긴다. raw 0은 canonical Smi-zero encoding이기도 하므로 이 testcase는 Smi case로 representation mismatch를 실행한다. ([최초 testcase](https://clusterfuzz.com/download?testcase_id=4789736853929984) / [이슈 reproduction](https://issues.chromium.org/issues/411802156))

### Fix regression은 선택한 정수를 throw 너머까지 live로 유지한다

regression test는 async-generator scaffolding을 단순한 `try`/`catch`로 바꾼다. `b >>= 0.0`이 `Int32` 값을 만들고, `bar(5)`가 throw하며, catch는 대응하는 exception phi를 JavaScript number로 읽는다.

```js
function bar(i) {
  if (i == 5) { ThrowSomething(); }
}

function foo(x) {
  let b = x + 2;
  try {
    for (let i = 0; i < 42; i++) {
      b >>= 0.0;
      bar(i);
    }
  } catch(e) {
    return b + 42;
  }
}
```

test는 `foo(5.3)`을 warm-up하고 optimization을 요청한 뒤 `49`를 기대한다. numeric parameter가 `Int32` producer를 제어하고, throwing call이 `ThrowingScope`에서 소비할 lazy-deopt frame을 선택한다. ([`regress-411802156.js`](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/test/mjsunit/turbolev/regress-411802156.js))

두 번의 warm-up에서 catch addition은 Smi operand `7`과 `42`만 관찰한다. 이 feedback은 `kSignedSmall`이며 phi input에 `CheckedSmiUntag`를 붙인다. optimized execution에서 even raw word는 Smi로 shift되고, odd raw word는 이 check에서 deopt한다. heap-reference path는 마지막 addition을 `return b`로 바꾼 뒤 위의 tagged store/load bridge에 result를 넘긴다. ([Signed-small addition lowering](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/src/maglev/maglev-graph-builder.cc#2875) / [`CheckedSmiUntag` 생성](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/src/maglev/maglev-graph-builder.cc#1740) / [`CheckedSmiUntag` translation](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/src/compiler/turboshaft/turbolev-graph-builder.cc#3803))

## Patch analysis {#patch}

`CL 6573553`은 `ThrowingScope` consumer를 바꾼다. `VirtualObject`를 처리하기 전에 `Identity` chain 전체를 따라가며, canonical node를 매핑한 뒤 그 node의 representation을 기록한다.

```cpp
const maglev::ValueNode* maglev_value =
    compact_frame->GetValueOf(owner, maglev_unit);
DCHECK_NOT_NULL(maglev_value);

while (maglev_value->Is<maglev::Identity>()) {
  maglev_value = maglev_value->input(0).node();
}

if (const maglev::VirtualObject* vobj =
        maglev_value->TryCast<maglev::VirtualObject>()) {
  maglev_value = vobj->allocation();
}

DCHECK(!maglev_value->Is<maglev::Identity>());
DCHECK(!maglev_value->Is<maglev::VirtualObject>());
V<Any> ts_value = builder_.Map(maglev_value);
__ SetVariable(var, ts_value);
builder_.RecordRepresentation(ts_value,
                              maglev_value->value_representation());
```

취약 경로에서 `maglev_value`는 `Map()`과 `RecordRepresentation()` 전에 `Int32` input으로 바뀐다. `InsertTaggingForPhis()`는 `kInt32`를 읽고 `ConvertInt32ToNumber()`를 생성해 tagged result를 exception phi에 넘긴다. 추가된 두 `DCHECK`는 canonicalization 뒤 `Identity`와 `VirtualObject`가 모두 제거되었는지 확인한다. ([수정된 `ThrowingScope`](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/src/compiler/turboshaft/turbolev-graph-builder.cc#5854) / [fix diff](https://chromium-review.googlesource.com/c/v8/v8/+/6573553))

`CL 6578316`은 Maglev의 `ExceptionHandlerTrampolineBuilder`에 `DCHECK(!source->Is<Identity>())`를 추가한다. 이 check는 일반 Maglev codegen에서 `DeoptInfoVisitor`를 지난 뒤 같은 invariant를 검증한다. Turbolev은 `ThrowingScope`에서 같은 unwrapping을 명시적으로 수행한다. ([후속 check](https://chromium.googlesource.com/v8/v8/+/8943c6f9223d7320dfae8c6332d6f8f41df91680/src/maglev/maglev-code-generator.cc#624))

## Timeline {#timeline}

공개 tracker는 type을 `Vulnerability`, priority를 `P2`, severity를 `S2`로 유지한다. triager는 Turbolev이 shipping되지 않았으므로 product impact를 none으로 기록했고, `Found In`에는 milestone 135, 136, 137이 남아 있다. CVE, fixed Chrome release, backport는 지정되어 있지 않다. ([이슈 기록](https://issues.chromium.org/issues/411802156))

| date | record |
| --- | --- |
| 2025-03-10 | [`CL 6338545`](https://chromium-review.googlesource.com/c/v8/v8/+/6338545)가 V8 `#99154`에 반영되어 frame-state `Identity` cleanup을 pre-regalloc traversal로 옮겼다. |
| 2025-03-20 | [`CL 6375323`](https://chromium-review.googlesource.com/c/v8/v8/+/6375323)이 Turbolev을 experimental feature에서 default-false flag로 바꿨다. |
| 2025-04-19 | Changheon Lee가 representation mismatch를 [보고했다](https://issues.chromium.org/issues/411802156). |
| 2025-05-22 | main fix인 [`CL 6573553`](https://chromium-review.googlesource.com/c/v8/v8/+/6573553)이 V8 `#100413`에 반영되었고, [`CL 6578316`](https://chromium-review.googlesource.com/c/v8/v8/+/6578316)이 `#100435`에 Maglev invariant check를 추가했다. |
| 2025-05-23 | ClusterFuzz가 V8 [`#100412:#100413`](https://clusterfuzz.com/revisions?job=linux_asan_d8_dbg&range=100412:100413) 구간에서 fix를 검증했다. |
| 2025-08-29 | [tracker](https://issues.chromium.org/issues/411802156)의 issue restriction이 해제되어 보고서가 공개되었다. |
