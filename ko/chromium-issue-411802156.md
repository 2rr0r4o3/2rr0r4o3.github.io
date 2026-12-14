---
layout: post
lang: ko
section: V8
title: "Issue 411802156"
description: "ThrowingScope가 Identity의 Tagged representation을 Word32 OpIndex에 기록해 retagging을 생략하고 pointer-compression cage의 4-byte 정렬 위치에 HeapObject reference를 형성한 과정."
date: 2026-12-14 13:01:31 +0900
target: V8 Turbolev
permalink: /ko/2026/12/09/chromium-issue-411802156.html
alternate_en: /2026/12/09/chromium-issue-411802156.html
alternate_ko: /ko/2026/12/09/chromium-issue-411802156.html
contents:
  - id: summary
    title: Word32 exception value를 Tagged로 오기록
  - id: background
    title: Catch edge의 value retagging
  - id: root-cause
    title: Frame state cleanup 뒤에 남은 Identity
  - id: impact
    title: Cage-relative reference와 tagged memory access
  - id: triggers
    title: Throwing frame state를 만드는 두 trigger
  - id: patch
    title: Representation handoff 복구
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 411802156
    url: https://issues.chromium.org/issues/411802156
  - title: 공개 poc.js 첨부 파일
    url: https://issues.chromium.org/action/issues/411802156/attachments/65025337
  - title: Regression 직전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8
  - title: Input-location allocation 지연 regression (CL 6338545)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6338545
  - title: Turbolev non-experimental flag 변경 (CL 6375323)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6375323
  - title: Fix 직전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce
  - title: ThrowingScope fix와 regression test (CL 6573553)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6573553
  - title: Maglev invariant assertion (CL 6578316)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6578316
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/LICENSE
---

> [English]({{ '/2026/12/09/chromium-issue-411802156.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 Maglev lazy-deopt frame state로 catch value를 구성하는 Turbolev 경로에서 발생한다. `ThrowingScope`가 남은 `Identity`의 `Tagged` representation을 untagged `Int32` input의 `OpIndex`에 연결하면 `InsertTaggingForPhis()`가 catch-edge retagging을 생략한다. throwing predecessor가 하나면 `Word32` operation이 직접 전달되고, 여러 개면 `Tagged` phi에 합쳐질 수 있다.

pointer compression을 적용한 x64 Release build에서는 손상된 catch value가 제어 가능한 32-bit payload를 tagged store/load bridge에 전달한다. field를 다시 읽으면 pointer-compression cage base가 더해져 cage에서 선택한 임의의 4-byte 정렬 offset을 가리키는 strong `HeapObject` reference를 형성한다. map이 일치하면 fixed-offset tagged read/write가 가능하다. Smi field는 모든 even encoding을 받고, marking이 꺼진 young host의 tagged field는 임의의 odd 32-bit word를 유지하며, old host나 marking 중인 host의 store는 write barrier를 거친다. 제어된 `HeapNumber` pointer, `elements` pointer와 length, `JSTypedArray` data pointer와 length는 unboxed `Float64`와 bounded in-sandbox memory access로 이어진다.

`CL 6338545` (`24bf2aef05ec`)는 frame state의 `Identity` cleanup을 Turbolev가 실행하지 않는 Maglev pre-regalloc pass로 옮겨 결함을 도입했다. `CL 6573553` (`36debe3a9abe`)은 `ThrowingScope`에서 `Identity` chain을 벗기고, `CL 6578316` (`8943c6f9223d`)은 Maglev exception codegen에서 같은 invariant를 검증한다.

## Background {#background}

### Tagged Variable은 catch edge로 Maglev representation을 전달한다

regression 전 `IterCatchHandlerPhis()`는 각 catch register에 `RegisterRepresentation::Tagged()` `Variable`을 선언했다. throwing predecessor마다 `ThrowingScope`가 `CompactInterpreterFrameState`에서 대응하는 Maglev node를 읽고 Turboshaft value로 매핑한 뒤, node의 원래 representation을 그 value와 함께 기록했다. ([`IterCatchHandlerPhis()`:5723–5753](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/compiler/turboshaft/maglev-graph-building-phase.cc#5723) / [`ThrowingScope`:5655–5681](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/compiler/turboshaft/maglev-graph-building-phase.cc#5655))

catch block에서 `InsertTaggingForPhis()`는 이 기록으로 untagged predecessor와 tagged `Variable`의 representation을 맞췄다. `kTagged`에는 conversion이 필요 없지만, `kInt32`이면 variable merging으로 exception phi를 만들기 전에 `ConvertInt32ToNumber()`를 선택했다. ([`InsertTaggingForPhis()`:767–803](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/compiler/turboshaft/maglev-graph-building-phase.cc#767))

```cpp
switch (maglev_representations_[ts_idx]) {
  case maglev::ValueRepresentation::kTagged:
    // Already tagged, nothing to do.
    break;
  case maglev::ValueRepresentation::kInt32:
    __ SetVariable(var, __ ConvertInt32ToNumber(V<Word32>::Cast(ts_idx)));
    break;
  // ...
}
```

따라서 매핑한 node와 함께 기록한 representation은 같은 value를 나타내야 했다.

### Phi untagging은 frame state에서 불필요한 conversion을 제거했다

`MaglevPhiRepresentationSelector`는 `TruncateNumberOrOddballToInt32`를 untagging operation으로 분류한다. input phi도 `Int32`가 되면 `UpdateUntaggingOfPhi()`가 source와 destination representation이 같음을 확인하고 이 conversion을 `Identity`로 덮어쓴다. ([`IsUntagging()`과 `UpdateUntaggingOfPhi()`:706–753](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/maglev/maglev-phi-representation-selector.cc#706))

```cpp
if (from_repr == to_repr) {
  if (from_repr == ValueRepresentation::kInt32) {
    if (phi->uses_require_31_bit_value() &&
        old_untagging->Is<CheckedSmiUntag>()) {
      old_untagging->OverwriteWith<CheckedSmiSizedInt32>();
      return;
    }
  }
  old_untagging->OverwriteWith<Identity>();
  return;
}
```

regression 전 selector는 이어서 eager-deopt와 lazy-deopt metadata에 모두 `BypassIdentities()`를 호출했다. `DeepForEachInputRemovingIdentities()`에서는 mutable node type이 `ValueNode*&`가 되므로 exception consumer가 읽기 전에 frame state에 저장된 각 pointer를 `Identity` input으로 교체했다. ([`DeepForEachInputRemovingIdentities()`:121–165, 218–229](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/maglev/maglev-deopt-frame-visitor.h#121) / [`BypassIdentities()`:1106–1115](https://chromium.googlesource.com/v8/v8/+/14a86378da47099bf9ee3e10528b73be11214ed8/src/maglev/maglev-phi-representation-selector.cc#1106))

```cpp
if (node->properties().can_eager_deopt()) {
  BypassIdentities(node->eager_deopt_info());
}
if (node->properties().can_lazy_deopt()) {
  BypassIdentities(node->lazy_deopt_info());
}
```

그 결과 lazy frame에는 untagged `Int32` node 자체가 들어갔다. `ThrowingScope`는 이 node를 매핑하고 `kInt32`를 기록해 catch-edge retagging invariant를 유지했다.

## RCA {#root-cause}

### `CL 6338545`는 cleanup을 Maglev pre-regalloc으로 옮긴다

`CL 6338545`는 selector 내부 cleanup을 제거하고 `DeoptInfoVisitor::VisitSingleFrame()`으로 합쳤다. mutable `EagerDeoptInfo`와 `LazyDeoptInfo`에서 `ValueNodeT`는 `ValueNode*&`이므로 `updated_f` 안의 대입이 frame-state pointer를 in-place로 바꾼다. ([`CL 6338545` diff](https://chromium.googlesource.com/v8/v8/+/24bf2aef05ec4b930feecc195874de204185f647^!/) / [`DeoptInfoVisitor::VisitSingleFrame()`:40–87, 112–130](https://chromium.googlesource.com/v8/v8/+/24bf2aef05ec4b930feecc195874de204185f647/src/maglev/maglev-deopt-frame-visitor.h#40))

```cpp
// DeoptInfoVisitor::VisitSingleFrame()
using DeoptFrameT = std::conditional_t<std::is_const_v<DeoptInfoT>,
                                       const DeoptFrame, DeoptFrame>;
using ValueNodeT =
    std::conditional_t<std::is_const_v<DeoptInfoT>, ValueNode*, ValueNode*&>;

template <bool skip_frame_result = false, typename Function>
void VisitSingleFrame(DeoptFrameT& frame, Function&& f) {
  auto updated_f = [&](ValueNodeT node) {
    DCHECK(!node->template Is<VirtualObject>());
    if (node->template Is<Identity>()) {
      node = node->input(0).node();
    }
    // ... InlinedAllocation and VirtualObject handling ...
    f(node);
  };
  switch (frame.type()) {
    case DeoptFrame::FrameType::kInterpretedFrame:
      updated_f(frame.as_interpreted().closure());
      frame.as_interpreted().frame_state()->ForEachValue(
          frame.as_interpreted().unit(),
          [&](ValueNode*& node, interpreter::Register reg) {
            // ... skip_frame_result handling ...
            updated_f(node);
          });
      break;
    // ...
  }
}
```

일반 Maglev는 phi selection 뒤 `LiveRangeAndNextUseProcessor::MarkCheckpointNodes()`를 실행한다. 여기서 mutable `ForEachInput()`이 pre-regalloc 단계에서 in-place 교체를 수행한다. 반면 Turbolev의 `AnyUseMarkingProcessor`는 eager-deopt와 lazy-deopt의 `ForEachInput()`을 호출하지 않고, dead-node sweeping 뒤 graph를 바로 변환한다. 앞서 조건부로 실행되는 `SweepIdentityNodes`도 phi selection보다 먼저 끝나 selector가 새로 만든 `Identity` node를 그대로 남긴다. ([`MarkCheckpointNodes()`:349–364](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-pre-regalloc-codegen-processors.h#349) / [`AnyUseMarkingProcessor`:202–247, 294–327](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-post-hoc-optimizations-processors.h#202) / [Turbolev optimization과 translation:6223–6264, 6312–6322](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#6223))

### `Identity` metadata는 공유 `OpIndex`의 representation을 덮어쓴다

Turbolev는 Maglev `Identity`에 대응하는 operation을 만들지 않는다. `Process(Identity)`는 wrapper를 input의 기존 `OpIndex`에 매핑한다. ([`Process(Identity)`:4711–4715](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#4711))

```cpp
maglev::ProcessResult Process(maglev::Identity* node,
                              const maglev::ProcessingState&) {
  SetMap(node, Map(node->input(0)));
  return maglev::ProcessResult::kContinue;
}
```

취약한 `ThrowingScope`는 `CompactInterpreterFrameState`에서 wrapper를 가져온다. wrapper를 input operation에 매핑하면서 `value_representation()`에는 wrapper 자체를 넘기므로, 하나의 representation record에 서로 다른 두 node가 결합된다. ([`ThrowingScope`:5854–5867](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#5854))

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

`ValueRepresentation::kTagged`는 enum의 0 값이다. `Identity::kProperties`는 `OpProperties::Pure()`이고 representation bit가 0으로 남으므로, input이 `Word32`를 생성해도 `Identity`는 `kTagged`를 반환한다. ([`ValueRepresentation`:608–615](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-ir.h#608) / [`OpProperties::Pure()`와 representation bit:1205–1209, 1323–1332](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-ir.h#1205) / [`Identity`:3001–3007](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-ir.h#3001))

```cpp
enum class ValueRepresentation : uint8_t {
  kTagged,
  kInt32,
  kUint32,
  kFloat64,
  kHoleyFloat64,
  kIntPtr
};

class Identity : public FixedInputValueNodeT<1, Identity> {
 public:
  static constexpr OpProperties kProperties = OpProperties::Pure();
  // ...
};
```

따라서 `RecordRepresentation()`은 input의 `Word32` `OpIndex`를 `kTagged`로 표시하고 `InsertTaggingForPhis()`는 no-op branch를 탄다. throwing predecessor가 하나면 catch `Variable`이 이 `Word32` operation을 직접 유지한다. predecessor가 여러 개면 edge마다 tagging을 처리한 뒤 `VariableReducer`가 서로 다른 value를 `Phi(...)[Tagged]`로 합치므로 malformed edge의 `Word32`가 input으로 들어간다. ([단일·복수 predecessor exception block:730–860](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#730) / [`VariableReducer::Bind()`와 `MergeOpIndices()`:94–127, 229–243](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/variable-reducer.h#94))

## Impact analysis {#impact}

### Tagged store/load bridge는 cage-relative reference를 만든다

손상된 catch value는 throwing predecessor가 하나면 직접 `Word32`로, 여러 개면 malformed `Phi(...)[Tagged]`로 `Return`에 도달한다. `Process(Return)`은 `Map(node->value_input())`을 그대로 넘긴다. assembler는 pop count 0을 추가하고, `ReturnOp::inputs_rep()`는 이 count에만 constraint를 두며 반환값에는 representation constraint를 적용하지 않는다. 최적화된 `box()`와 `unbox()` helper가 tagged store/load bridge를 구성한다. ([`Process(Return)`:4650–4653](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#4650) / [`ReturnOp::inputs_rep()`:4353–4373](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/operations.h#4353))

```js
function box(v) { return {v: v}; }
function unbox(o) { return o.v; }
```

사전 tagged feedback은 `box()`의 `v` property를 `Representation::Tagged()` field로 specialize해 `MemoryRepresentation::AnyTagged()`를 사용하는 `StoreTaggedFieldWithWriteBarrier`를 만든다. `MemoryOptimizationReducer`는 receiver가 현재 또는 folded young allocation임을 확인하고 store를 `kNoWriteBarrier`로 바꾼다. 이 판단에는 runtime marking-state 검사가 없다. ([`MemoryAnalyzer`와 `REDUCE_INPUT_GRAPH(Store)`:129–160, 210–228](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/memory-optimization-reducer.h#129))

```cpp
// MemoryAnalyzer::IsPartOfLastAllocation()
bool IsPartOfLastAllocation(const Operation* op) {
  const AllocateOp* allocation = UnwrapAllocate(&input_graph, op);
  if (allocation == nullptr) return false;
  if (state.last_allocation == nullptr) return false;
  if (state.last_allocation->type != AllocationType::kYoung) return false;
  if (state.last_allocation == allocation) return true;
  auto it = folded_into.find(allocation);
  if (it == folded_into.end()) return false;
  return it->second == state.last_allocation;
}

// MemoryOptimizationReducer::REDUCE_INPUT_GRAPH(Store)
if (analyzer_->skipped_write_barriers.count(ig_index)) {
  __ Store(__ MapToNewGraph(store.base()), __ MapToNewGraph(store.index()),
           __ MapToNewGraph(store.value()), store.kind, store.stored_rep,
           WriteBarrierKind::kNoWriteBarrier, store.offset,
           store.element_size_log2,
           store.maybe_initializing_or_transitioning,
           store.indirect_pointer_tag());
  return V<None>::Invalid();
}
```

`Word32`를 만드는 x64 instruction은 register 상위 절반을 0으로 만들므로 반환된 raw value를 직접 역참조하면 unmapped low-4-GB guard에 진입한다. `MacroAssembler::StoreTaggedField()`는 `movl`로 제어 가능한 하위 word를 기록한다. `unbox()`는 `kX64MovqDecompressTagged`를 선택한다. `MacroAssembler::DecompressTagged()`는 `movl`로 다시 읽은 뒤 `kPtrComprCageBaseRegister`를 더하며, 그 사이에는 역참조가 없다. ([`StoreTaggedField()`와 `DecompressTagged()`:350–405](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/codegen/x64/macro-assembler-x64.cc#350) / [`GetLoadOpcode()`:833–881](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/backend/x64/instruction-selector-x64.cc#833) / [low-4-GB reservation:247–259](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/sandbox/sandbox.cc#247))

```cpp
void MacroAssembler::StoreTaggedField(Operand dst_field_operand,
                                      Register value) {
  if (COMPRESS_POINTERS_BOOL) {
    movl(dst_field_operand, value);
  } else {
    movq(dst_field_operand, value);
  }
}

void MacroAssembler::DecompressTagged(Register destination,
                                      Operand field_operand) {
  ASM_CODE_COMMENT(this);
  movl(destination, field_operand);
  addq(destination, kPtrComprCageBaseRegister);
}
```

| 저장한 `Word32` | 다시 읽은 tagged value | 첫 `HeapObject` consumer 동작 |
| --- | --- | --- |
| `raw & 1 == 0` | 값이 `int32(raw) >> 1`인 Smi | Smi path를 선택한다 |
| `raw & 3 == 1` | strong reference `val = cage_base + uint32(raw)` | 4-byte 정렬 object base `val - 1`을 사용한다 |
| `raw & 3 == 3` | `kWeakHeapObjectTag` bit pattern | bit-0 Smi 검사를 우회하고 의도한 object보다 2 bytes 어긋난 `val - 1`로 진입한다 |

### `CheckMaps` 통과 뒤 fixed-offset tagged access가 실행된다

`raw & 3 == 1`이면 producer가 pointer-compression cage 안의 임의 4-byte 정렬 object base를 선택한다. specialized property access는 Smi를 거른 뒤 `CheckMaps()`에 도달한다. machine lowering은 `LoadMapField()`로 receiver map을 얻고 일치하지 않으면 deopt한다. map이 일치해야 뒤의 fixed-offset `LoadTaggedField()` 또는 `StoreTaggedField()`가 실행된다. ([`REDUCE(CheckMaps)`:2918–2957](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/machine-lowering-reducer-inl.h#2918))

Tagged-base load와 store는 compiled offset을 적용하기 전에 receiver에서 `kHeapObjectTag`를 뺀다. pointer compression에서는 tagged slot 하나가 4 bytes이고, `JSObject::kHeaderSize`는 세 slot인 12 bytes다. in-object property가 하나인 target은 16-byte `JSObject`이며, 해당 property는 object offset `0xc`에 놓인다. `kHeapObjectTag == 1`이므로 forged tagged receiver `cage_base + uint32(raw)`는 `cage_base + uint32(raw) + 0xb`에 접근한다. ([`LoadOp`과 `StoreOp` addressing:2839–2844, 3367–3369](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/operations.h#2839) / [`kTaggedSize`:521–544](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/common/globals.h#521) / [`kHeapObjectTag`와 `kJSObjectHeaderSize`:71–88, 856–873](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/include/v8-internal.h#71))

`Representation::Smi()` field는 value를 검사하고 no-barrier store를 생성하므로 모든 even 32-bit Smi encoding을 기록한다. `Representation::Tagged()` field는 value type 검사를 생략하고 full write barrier를 요청한다. x64 backend는 Smi와 host-page 조건보다 먼저 물리적인 4-byte store를 수행한다. marking이 꺼진 young host page에서는 `kPointersFromHereAreInterestingMask`가 clear라서 fast path가 value page를 읽지 않고 끝나며 임의의 odd 32-bit word가 기록된 상태로 남는다. old host나 marking 중인 host는 `OutOfLineRecordWrite`로 진입해 value를 decompress하고 decoded page를 검사한 뒤 필요하면 barrier stub을 호출한다. ([`TryBuildStoreField()`:5933–5937, 5962–5980, 6012–6023](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-graph-builder.cc#5933) / [x64 write-barrier path:397–454, 1838–1864](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/backend/x64/code-generator-x64.cc#397) / [host-page flag:199–236, 261–268](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/heap/memory-chunk.cc#199))

`LoadDoubleField`와 `StoreDoubleField`는 forged receiver에서 제어된 `HeapNumber` pointer를 읽어 unboxed `Float64`에 접근한다. fast double-element access는 제어된 `elements` pointer와 JSArray 또는 backing-store length를 읽은 뒤 `FixedDoubleArray` element operation을 사용한다. `JSTypedArray` access는 bounded length와 decoded sandboxed data/base pointer를 읽은 뒤 `LoadTypedElement` 또는 `StoreTypedElement`를 실행하므로 bounded in-sandbox memory access로 이어진다. ([`LoadDoubleField`와 `StoreDoubleField`:2980–2985, 3076–3082](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#2980) / [fast double-element setup:6816–6829, 6897–6919](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-graph-builder.cc#6816) / [typed-array bounds와 data access:3178–3204, 5598–5633](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#3178))

## Trigger mechanics {#triggers}

### Async-generator의 non-peeled loop가 throwing frame에 `Identity`를 남긴다

공개 첨부 파일은 argument 없이 `f2()`를 호출한다. 관련 부분은 다음과 같다. ([공개 `poc.js`](https://issues.chromium.org/action/issues/411802156/attachments/65025337))

```js
for (let v0 = 0; v0 < 5; v0++) {
  async function* f2(a3, a4) {
    // ...
    for (let i = 0; i < 5; i++) {
      a4 >>= 0.0;
      // ...
      a4();
    }
    return a3;
  }
  const v16 = f2.call();
  v16.next(v16, v0, v0);
}
```

누락된 `a4` parameter는 pre-loop phi에 들어가며 이 phi는 `Tagged`를 유지한다. 따라서 peeled iteration의 `CheckedTruncateNumberOrOddballToInt32`도 그대로 남는다. non-peeled body에서는 `TruncateNumberOrOddballToInt32`가 inner loop phi를 읽는다. phi selection이 이 phi를 `Int32`로 바꾸면 body의 conversion만 `Int32`-to-`Int32` operation이 되어 `Identity`로 교체되고, non-peeled `a4()` call은 이 wrapper를 lazy-deopt frame에 남긴다. runtime value는 0이고 하위 32-bit 값은 canonical Smi-zero encoding이다. ([checked/truncating conversion 선택:1718–1750](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/maglev/maglev-graph-builder.cc#1718))

### Regression testcase는 `b`의 `Identity`를 남겨 32-bit payload를 제어한다

원본 `regress-411802156.js`는 `--allow-natives-syntax --turbolev`로 실행하는 mjsunit test다. `assertEquals()`는 mjsunit harness가 제공한다. `ThrowSomething()`은 test file과 harness 어디에도 정의되어 있지 않아 `bar(5)`에서 발생한 `ReferenceError`를 바깥 `catch`가 받는다. 아래 코드는 원본 test body다. ([`regress-411802156.js`:5–29](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/test/mjsunit/turbolev/regress-411802156.js#5))

```js
// Flags: --allow-natives-syntax --turbolev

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

%NeverOptimizeFunction(bar);
%PrepareFunctionForOptimization(foo);
assertEquals(49, foo(5.3));
assertEquals(49, foo(5.3));

%OptimizeFunctionOnNextCall(foo);
assertEquals(49, foo(5.3));
```

`let b = x + 2`는 loop phi에 값을 공급하고, loop body의 `b >>= 0.0`은 `TruncateNumberOrOddballToInt32(Number)`를 만든다. phi가 `Int32`로 선택되면 selector가 conversion을 `Identity`로 교체하며, `bar(i)`는 throw하기 전에 이 wrapper를 lazy-deopt frame에 저장한다.

공개 test의 `return b + 42`는 `kSignedSmall` feedback을 만들고 Smi로 제한된 arithmetic path에서 catch value를 소비한다. `x = 5.3`이면 malformed raw value는 `7`이며 Smi check가 deopt path를 선택한다. 마지막을 `return b`로 바꾸면 `x`가 `ToInt32(x + 2)`를 거쳐 임의의 32-bit 결과를 제어하고, 그 raw `Word32`를 `box()`와 `unbox()`에 넘긴다.

## Patch analysis {#patch}

### `CL 6573553`은 `ThrowingScope`에서 `Identity` chain을 벗긴다

`CL 6573553`은 frame value를 representation handoff 양쪽에 쓰기 전에 canonicalize한다. `while` loop가 전체 `Identity` chain을 벗긴다. 두 `DCHECK`는 Debug build에서 `Map()`과 `RecordRepresentation()` 호출 전에 `Identity`와 `VirtualObject`가 남지 않았음을 검증한다. ([`CL 6573553` diff](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924^!/) / [수정된 `ThrowingScope`:5854–5872](https://chromium.googlesource.com/v8/v8/+/36debe3a9abe6c78eb2e4fc470bf1c0226eb4924/src/compiler/turboshaft/turbolev-graph-builder.cc#5854))

```diff
 const maglev::ValueNode* maglev_value =
     compact_frame->GetValueOf(owner, maglev_unit);
 DCHECK_NOT_NULL(maglev_value);
 
+while (maglev_value->Is<maglev::Identity>()) {
+  maglev_value = maglev_value->input(0).node();
+}
+
 if (const maglev::VirtualObject* vobj =
         maglev_value->TryCast<maglev::VirtualObject>()) {
   maglev_value = vobj->allocation();
 }
 
+DCHECK(!maglev_value->Is<maglev::Identity>());
+DCHECK(!maglev_value->Is<maglev::VirtualObject>());
 V<Any> ts_value = builder_.Map(maglev_value);
```

다른 `CompactInterpreterFrameState` consumer는 이미 별도 경로를 사용한다. `BuildFrameState()`는 closure, parameter, context, local, live accumulator를 `AddDeoptInput()`에 넘기고, register-aware overload는 lazy result register를 unused로 기록한다. 유지되는 각 input에 대해 base overload의 단일 `if`가 `Identity` 하나를 벗긴 뒤 `DCHECK`가 그 input이 또 다른 `Identity`가 아님을 검증하고, 이어 `MachineType`을 구해 `Map()`을 호출한다. 이 경로는 `MachineType`을 deopt frame에 직접 전달하므로 이 CL이 바꾸는 범위는 `ThrowingScope`의 representation handoff다. ([`BuildFrameState()`와 `AddDeoptInput()`:5097–5138, 5158–5190](https://chromium.googlesource.com/v8/v8/+/74fa90e90a2fb6eaa1b86149de87a072011e91ce/src/compiler/turboshaft/turbolev-graph-builder.cc#5097))

### `CL 6578316`은 Maglev codegen에서 invariant를 검증한다

`CL 6578316`은 virtual-object resolution 뒤 `ExceptionHandlerTrampolineBuilder`에 Debug assertion을 추가한다. 일반 Maglev는 `DeoptInfoVisitor`가 frame state를 갱신한 뒤 이 지점에 도달하므로 `Identity`가 남아 있으면 invariant 위반이다. 이 guard는 일반 Maglev codegen에만 적용되며 Release build에서는 제거된다. ([`CL 6578316` diff](https://chromium.googlesource.com/v8/v8/+/8943c6f9223d7320dfae8c6332d6f8f41df91680^!/) / [`ExceptionHandlerTrampolineBuilder`:612–632](https://chromium.googlesource.com/v8/v8/+/8943c6f9223d7320dfae8c6332d6f8f41df91680/src/maglev/maglev-code-generator.cc#612))

```diff
 // All registers must have been spilled due to the call.
 DCHECK(!source->allocation().IsRegister());
 
+// The DeoptInfoVisitor should unwrap identity nodes in frame states.
+DCHECK(!source->Is<Identity>());
 
 switch (source->properties().value_representation()) {
```

## Timeline {#timeline}

| date | record                                                                                 |
| --- | -------------------------------------------------------------------------------------- |
| 2025-04-19 | [보고](https://issues.chromium.org/issues/411802156#comment1)                            |
| 2025-05-22 | [`CL 6573553` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/6573553) |
| 2025-05-22 | [`CL 6578316` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/6578316) |
