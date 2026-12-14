---
layout: post
lang: ko
section: V8
title: "Issue 339759428"
description: "Maglev의 lazy-deopt point 누락이 saved return PC를 손상시키고, 해당 PC가 소비되는 상황에서 shifted instruction decoding과 out-of-bounds memory access로 전개되는 과정."
date: 2026-12-06 23:23:02 +0900
target: V8 Maglev
permalink: /ko/2026/12/04/chromium-issue-339759428.html
alternate_en: /2026/12/04/chromium-issue-339759428.html
alternate_ko: /ko/2026/12/04/chromium-issue-339759428.html
contents:

  - id: summary
    title: RegExp literal call의 return PC
  - id: background
    title: RegExp literal에서 builtin call까지
  - id: deopt-state
    title: return PC에서 interpreter frame까지
  - id: root-cause
    title: literal call에서 빠진 deopt metadata
  - id: impact
    title: -1이 instruction pointer가 되는 과정
  - id: patch
    title: CanThrow()와 DefineLazyDeoptPoint가 바꾼 것
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 339759428
    url: https://issues.chromium.org/issues/339759428
  - title: independent ClusterFuzz report (Chromium 이슈 339065337)
    url: https://issues.chromium.org/issues/339065337
  - title: plain-JavaScript duplicate report (Chromium 이슈 340109206)
    url: https://issues.chromium.org/issues/340109206
  - title: throw 시 lazy-deopt regression (CL 5516582)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5516582
  - title: V8 Maglev design overview
    url: https://v8.dev/blog/maglev
  - title: pre-fix V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08
  - title: V8 main fix (CL 5544144)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5544144
  - title: V8 12.6 backport (CL 5596527)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5596527
  - title: V8 12.0 LTS backport (CL 5638177)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5638177
  - title: Chrome M126 severity guidelines
    url: https://chromium.googlesource.com/chromium/src/+/refs/tags/126.0.6478.33/docs/security/severity-guidelines.md
  - title: direct V8 precedent (Chromium 이슈 40054275)
    url: https://issues.chromium.org/issues/40054275
  - title: CVE-2021-21118 root fix
    url: https://chromium.googlesource.com/v8/v8/+/b837e0338963611c08344cbb6f655a0abd9238c1
  - title: Chrome 88 security update
    url: https://chromereleases.googleblog.com/2021/01/stable-channel-update-for-desktop_19.html
  - title: CVE-2021-21118 NVD 기록
    url: https://nvd.nist.gov/vuln/detail/CVE-2021-21118
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/LICENSE
corrections:
  - date: 2026-12-06
    note: "`CreateRegExpLiteral` call의 lazy-deopt point 누락"

---

> [English]({{ '/2026/12/04/chromium-issue-339759428.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 Maglev의 `CreateRegExpLiteral` call node의 처리로부터 기인한다. 수정 전 node에는 live interpreter state를 복원할 frame translation도, call의 return PC를 lazy-deopt trampoline에 연결할 정확한 mapping도 없었다. `40a900106cc8` 경로가 공유 Maglev `Code` object를 deoptimization 대상으로 표시하고 live activation을 순회하면, RegExp call의 return PC를 찾는 lookup은 명시적인 default entry `(deopt_index=-1, trampoline_pc=-1)`를 만든다. ([exact-match lookup과 default entry](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/maglev-safepoint-table.cc#51))

`ActivationsFinder`는 `trampoline_pc`를 현재 code의 instruction start를 기준으로 한 offset으로 해석한다. `-1`이 소비되면 address arithmetic은 `instruction_start() - 1`을 만들고, `ReplacePC`는 그 address를 activation의 saved return-PC slot에 쓴다. 해당 activation이 이 slot을 통해 resume하거나 return할 경우, decoding은 instruction body보다 한 byte 앞에서 시작된다. 이때 `InstructionStream` header 또는 padding의 마지막 byte와 function prologue가 기존과 다른 variable-length instruction stream을 이룬다. ([saved-PC replacement](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#364) / [`InstructionStream` layout](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/objects/instruction-stream.h#38) / [x64 saved-PC store](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/execution/pointer-authentication-dummy.h#27))

metadata의 누락은 `CreateRegExpLiteral` builtin call을 추가한 `dc0be4e3768b`에서 도입되었으며, 트리거 가능한 조건은 `40a900106cc8`의 도입을 통해 구성되었다. 한 번도 실행되지 않은 catch block에 처음 exception이 들어오면, 이 commit부터 V8이 표시된 Maglev code를 공유하는 모든 live activation을 deoptimize했다. `f2c545830d05`는 `CanThrow()`로 frame state를 만들고 `DefineLazyDeoptPoint`로 그 state를 RegExp call의 return PC에 연결한다.

## Background {#background}

### Ignition은 새 RegExp를 accumulator에 쓴다

parser는 RegExp의 pattern과 flags를 검사한 뒤 `RegExpLiteral` AST node를 만든다. bytecode의 두 `kIdx` operand는 각각 constant pool의 pattern string과 literal site에 배정한 feedback slot을 가리킨다. `kFlag16`에는 RegExp option bits가 들어간다. 이때 bytecode declaration의 `kWriteAccumulator`는 연산의 종료 시점에서 accumulator의 이전 값을 새 값로 덮어쓰는 동작을 의미한다. ([`bytecodes.h:314–315`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/interpreter/bytecodes.h#314) / [bytecode emission](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/interpreter/bytecode-generator.cc#3541) / [pattern의 constant-pool 등록](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/interpreter/bytecode-array-builder.cc#1045))

```cpp
V(CreateRegExpLiteral, ImplicitRegisterUse::kWriteAccumulator,               \
  OperandType::kIdx, OperandType::kIdx, OperandType::kFlag16)                \
```

Ignition handler는 첫 번째 operand로 constant pool에서 pattern string을 읽는다. 두 번째와 세 번째 operand는 각각 `TaggedIndex`와 `Smi`로 바꿔 constructor helper에 넘긴다. call 뒤에는 `SetAccumulator`와 `Dispatch`가 이어지므로, 다음 bytecode가 읽는 accumulator에는 이 call이 반환한 `JSRegExp`가 들어간다. ([`interpreter-generator.cc:2411–2426`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/interpreter/interpreter-generator.cc#2411))

```cpp
IGNITION_HANDLER(CreateRegExpLiteral, InterpreterAssembler) {
  TNode<String> pattern = CAST(LoadConstantPoolEntryAtOperandIndex(0));
  TNode<HeapObject> feedback_vector = LoadFeedbackVector();
  TNode<TaggedIndex> slot = BytecodeOperandIdxTaggedIndex(1);
  TNode<Smi> flags =
      SmiFromInt32(UncheckedCast<Int32T>(BytecodeOperandFlag16(2)));
  TNode<Context> context = GetContext();

  TVARIABLE(JSRegExp, result);

  ConstructorBuiltinsAssembler constructor_assembler(state());
  result = constructor_assembler.CreateRegExpLiteral(feedback_vector, slot,
                                                     pattern, flags, context);
  SetAccumulator(result.value());
  Dispatch();
}
```

### Maglev는 inline allocation으로 object를 만들거나 builtin call을 만든다

Maglev가 같은 bytecode를 읽을 때 `SetAccumulator`는 두 path에서 각각 기능한다. heap broker에서 이 slot의 RegExp boilerplate description을 읽을 수 있으면 `BuildInlinedAllocation`이 만든 node를 accumulator에 넣고 바로 돌아간다. `IsInsufficient()`가 참이면 아래쪽의 `AddNewNode`가 같은 accumulator에 builtin call result를 넣을 node를 만든다. ([`maglev-graph-builder.cc:9550–9576`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-graph-builder.cc#9550) / [heap broker의 feedback lookup](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/compiler/js-heap-broker.cc#651))

```cpp
void MaglevGraphBuilder::VisitCreateRegExpLiteral() {
  // CreateRegExpLiteral <pattern_idx> <literal_idx> <flags>
  compiler::StringRef pattern = GetRefOperand<String>(0);
  FeedbackSlot slot = GetSlotOperand(1);
  uint32_t flags = GetFlag16Operand(2);
  compiler::FeedbackSource feedback_source{feedback(), slot};
  compiler::ProcessedFeedback const& processed_feedback =
      broker()->GetFeedbackForRegExpLiteral(feedback_source);
  if (!processed_feedback.IsInsufficient()) {
    compiler::RegExpBoilerplateDescriptionRef literal =
        processed_feedback.AsRegExpLiteral().value();
    compiler::NativeContextRef native_context =
        broker()->target_native_context();
    compiler::MapRef map =
        native_context.regexp_function(broker()).initial_map(broker());
    SetAccumulator(BuildInlinedAllocation(
        CapturedObject::CreateRegExpLiteral(zone(), broker(), map, literal),
        AllocationType::kYoung));
    // TODO(leszeks): Don't eagerly clear the raw allocation, have the next side
    // effect clear it.
    ClearCurrentAllocationBlock();
    return;
  }
  // Fallback.
  SetAccumulator(
      AddNewNode<CreateRegExpLiteral>({}, pattern, feedback_source, flags));
}
```

inline path는 boilerplate의 data, source, flags로 새 object를 만들고 `lastIndex`는 initial value로 채운다. fallback path에서 `AddNewNode`의 `{}`는 SSA input이 비어 있다는 뜻이다. pattern, feedback source, flags는 node field에 있다. emitter는 그 field를 call argument로 쓰고 `DefineAsFixed(this, kReturnRegister0)`로 return register를 정한다. ( [inline object의 field 구성](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-ir.cc#577) / [call node 선언](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-ir.h#5355) / [call argument와 return location](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-ir.cc#3837))

### builtin이 exception을 반환하는 path

Ignition과 Maglev가 공통으로 쓰는 `ConstructorBuiltinsAssembler::CreateRegExpLiteral`에서도 path가 구분된다. 이 helper는 runtime에 feedback slot을 읽는다. feedback vector가 없거나 literal site에 boilerplate가 없으면 `call_runtime`으로 가고, boilerplate가 있으면 복사할 field를 그 자리에서 읽어 새 object를 채운다. Maglev를 경유하는 경로는 compile time에 읽은 `ProcessedFeedback`으로 code를 고르고, 아래의 경로는 이미 실행 중인 code가 runtime에 object를 만든다. ([`builtins-constructor-gen.cc:440–446`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/builtins/builtins-constructor-gen.cc#440) / [boilerplate로 object를 채우는 code](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/builtins/builtins-constructor-gen.cc#458))

```cpp
GotoIf(IsUndefined(maybe_feedback_vector), &call_runtime);

TVARIABLE(JSRegExp, result);
TNode<FeedbackVector> feedback_vector = CAST(maybe_feedback_vector);
TNode<Object> literal_site =
    CAST(LoadFeedbackVectorSlot(feedback_vector, slot));
GotoIfNot(HasBoilerplate(literal_site), &call_runtime);
```

`call_runtime`으로 오면 처음 전달된 feedback vector, slot, pattern, flags가 `Runtime::kCreateRegExpLiteral`로 이어진다. ([`builtins-constructor-gen.cc:494–502`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/builtins/builtins-constructor-gen.cc#494))

```cpp
BIND(&call_runtime);
{
  result = CAST(CallRuntime(Runtime::kCreateRegExpLiteral, context,
                            maybe_feedback_vector, slot, pattern, flags));
  Goto(&end);
}

BIND(&end);
return result.value();
```

runtime은 `JSRegExp::New`를 호출하고 object를 받지 못하면 `ASSIGN_RETURN_FAILURE_ON_EXCEPTION`에서 V8의 exception sentinel을 반환한다. 따라서 caller는 object를 받는 normal path와 exception path를 모두 처리해야 한다. ([`runtime-literals.cc:630–633`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/runtime/runtime-literals.cc#630) / [exception sentinel을 반환하는 macro](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/execution/isolate.h#254))

```cpp
Handle<JSRegExp> regexp_instance;
ASSIGN_RETURN_FAILURE_ON_EXCEPTION(
    isolate, regexp_instance,
    JSRegExp::New(isolate, pattern, JSRegExp::Flags(flags)));
```

`JSRegExp::New`가 부르는 `Initialize`에서는 `RegExp::Compile`의 failure가 `RETURN_ON_EXCEPTION`을 거쳐 올라온다. ([`js-regexp.cc:425–429`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/objects/js-regexp.cc#425))

```cpp
RETURN_ON_EXCEPTION(
    isolate,
    RegExp::Compile(isolate, regexp, source, JSRegExp::AsRegExpFlags(flags),
                    backtrack_limit),
    JSRegExp);
```

## return PC에서 interpreter frame까지 {#deopt-state}

### live `r0`와 새 accumulator value

임의의 bytecode가 interpreter register `r0`과 accumulator를 모두 읽는다고 가정하자. `r0`에는 call 전의 value가 남고 accumulator에는 직전에 생성된 RegExp object가 들어가야 한다. graph builder가 두 value를 구별하는 첫 번째 기준은 bytecode의 `kWriteAccumulator` flag다. `GetResultLocationAndSizeForBytecode`는 이 flag를 읽고 result location을 `virtual_accumulator()`, result count를 `1`로 정한다. ([`maglev-graph-builder.cc:1032–1037`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-graph-builder.cc#1032))

```cpp
if (interpreter::BytecodeOperands::WritesAccumulator(implicit_use)) {
  // If we write the accumulator, we shouldn't also write an output register.
  DCHECK(!(GetResultLocationAndSizeHelper<
           0, operands...>::HasOutputRegisterOperand()));
  return {interpreter::Register::virtual_accumulator(), 1};
}
```

node에 `can_lazy_deopt()` property가 켜져 있으면 `AttachLazyDeoptInfo`는 call 전 interpreter state로 frame state를 만든다. result location과 count는 `LazyDeoptInfo`에 별도로 저장하며, 새 accumulator result는 이 시점의 frame state에 존재하지 않는다. ([`maglev-graph-builder.h:983–988`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-graph-builder.h#983))

```cpp
if constexpr (NodeT::kProperties.can_lazy_deopt()) {
  auto [register_result, register_count] = GetResultLocationAndSize();
  new (node->lazy_deopt_info()) LazyDeoptInfo(
      zone(), GetDeoptFrameForLazyDeopt(register_result, register_count),
      register_result, register_count, current_speculation_feedback_);
}
```

`GetDeoptFrameForLazyDeoptHelper`는 `GetOutLiveness()`의 output liveness를 바탕으로 compact frame state를 만든다. frame의 value를 순회하면서 result range에 속하는 register는 `AddDeoptUse` 대상에서 제외한다. 이 result range에는 accumulator 하나만 있으므로 `r0`에는 deopt use가 추가되고, 이전 accumulator value에는 추가되지 않는다. call 뒤에도 `r0`가 남아 있어야 한다는 제약조건이 이 지점에서 register allocator로 전달된다. ([Maglev deoptimization design](https://v8.dev/blog/maglev#deoptimization) / [`maglev-graph-builder.cc:1181–1209`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-graph-builder.cc#1181))

```cpp
InterpretedDeoptFrame ret(
    *compilation_unit_,
    zone()->New<CompactInterpreterFrameState>(*compilation_unit_, liveness,
                                              current_interpreter_frame_),
    GetClosure(), BytecodeOffset(iterator_.current_offset()),
    current_source_position_, GetParentDeoptFrame());
ret.frame_state()->ForEachValue(
    *compilation_unit_, [this, result_location, result_size](
                            ValueNode* node, interpreter::Register reg) {
      if (result_size == 0 ||
          !base::IsInRange(reg.index(), result_location.index(),
                           result_location.index() + result_size - 1)) {
        AddDeoptUse(node);
      }
    });
AddDeoptUse(ret.closure());
```

### `r0`의 restore location을 정한다

frame state의 `r0`은 아직 IR `ValueNode`다. `AllocateLazyDeopt`가 deopt input을 따라가며 각 value에 `Spill`을 요청하고, 실제로 읽을 수 있는 location을 `InputLocation`에 기록한다. 예시의 `r0` value가 slot `S`에 보존됐다면 그 slot이 frame translation의 input이 된다. `UpdateUse`에는 그 location의 use를 넘긴다. ([`maglev-regalloc.cc:683–685`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-regalloc.cc#683) / [deopt input use 표시](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-compiler.cc#393) / [frame translation 생성](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1057))

```cpp
Spill(node);
input->InjectLocation(node->loadable_slot());
UpdateUse(node, input);
```

### frame translation은 accumulator slot을 placeholder로 남긴다

slot `S`가 할당된 `r0`의 경우 `InputLocation`은 stack slot을 가리킨다. `BuildDeoptFrameSingleValue`는 그 location과 value representation (`repr`)을 읽어 `BuildDeoptStoreStackSlot`에 넘긴다. 이렇게 기록된 translation instruction은 deoptimizer가 같은 slot에서 value를 읽게 한다. ([local iteration](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1513) / [`maglev-code-generator.cc:1462–1474`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1462))

```cpp
if (input_location->operand().IsConstant()) {
  translation_array_builder_->StoreLiteral(
      GetDeoptLiteral(*value->Reify(local_isolate_)));
} else {
  const compiler::AllocatedOperand& operand =
      compiler::AllocatedOperand::cast(input_location->operand());
  ValueRepresentation repr = value->properties().value_representation();
  if (operand.IsAnyRegister()) {
    BuildDeoptStoreRegister(operand, repr);
  } else {
    BuildDeoptStoreStackSlot(operand, repr);
  }
}
```

`return_offset`은 translation frame 끝부터 역으로 계산된다. accumulator는 `[parameters..., locals..., accumulator]`의 마지막이므로 offset은 0이다. ([`maglev-code-generator.cc:1148–1153`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1148))

```cpp
// Return offsets are counted from the end of the translation frame,
// which is the array [parameters..., locals..., accumulator]. Since
// it's the end, we don't need to worry about earlier frames.
int return_offset;
if (result_location == interpreter::Register::virtual_accumulator()) {
  return_offset = 0;
```

`BeginInterpretedFrame`은 이 offset과 앞서 구한 `result_size`를 translation frame header에 쓴다. 여기 기록되는 `(0, 1)`은 `(return_value_offset, return_value_count)`다. node의 result location과 count는 `(virtual_accumulator(), 1)`이며, `BuildDeoptFrameValues` 역시 이 result range를 받는다. ([`maglev-code-generator.cc:1169–1175`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1169) / [translation-frame header encoding](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/frame-translation-builder.cc#340))

```cpp
translation_array_builder_->BeginInterpretedFrame(
    frame.bytecode_position(),
    GetDeoptLiteral(GetSharedFunctionInfo(frame)),
    frame.unit().register_count(), return_offset, result_size);

BuildDeoptFrameValues(frame.unit(), frame.frame_state(), frame.closure(),
                      current_input_location, result_location, result_size);
```

이제 accumulator가 result range에 있으므로 아래의 `InReturnValues`가 참이 되고 `StoreOptimizedOut()`을 내보낸다. 이전 accumulator value가 들어갈 자리에 optimized-out placeholder를 남기는 셈이다. frame writer는 header의 `(0, 1)`을 읽고 그 자리를 saved return register의 value로 채운다. ([`maglev-code-generator.cc:1533–1540`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1533))

```cpp
if (checkpoint_state->liveness()->AccumulatorIsLive() &&
    !InReturnValues(interpreter::Register::virtual_accumulator(),
                    result_location, result_size)) {
  ValueNode* value = checkpoint_state->accumulator(compilation_unit);
  BuildDeoptFrameSingleValue(value, input_location);
} else {
  translation_array_builder_->StoreOptimizedOut();
}
```

### return PC를 safepoint table에 등록한다

builtin call의 return PC를 `P`라고 두자. `DefineLazyDeoptPoint`는 해당 code offset을 `LazyDeoptInfo`에 넣고, 이 object를 `PushLazyDeopt`로 이후 code-generation phase에 넘긴다. 이어 `DefineSafepoint`로 같은 location을 등록한다. 이 시점에는 frame reconstruction에 필요한 frame과 그 frame을 식별하는 call site가 짝지어져 있다. ([`maglev-assembler.h:803–807`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-assembler.h#803))

```cpp
inline void MaglevAssembler::DefineLazyDeoptPoint(LazyDeoptInfo* info) {
  info->set_deopting_call_return_pc(pc_offset_for_safepoint());
  code_gen_state()->PushLazyDeopt(info);
  safepoint_table_builder()->DefineSafepoint(this);
}
```

`EmitDeopts`는 work list를 돌면서 frame translation을 serialize하고 `kDeoptimizationEntry_Lazy`를 호출하는 code를 생성한다. 그 call로 들어가는 code sequence를 trampoline이라 한다. `UpdateDeoptimizationInfo`는 `P`의 offset으로 이미 등록한 safepoint를 찾고, 그 entry에 trampoline offset과 `deopt_index`를 함께 적는다. ( [frame translation과 trampoline emission](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1738) / [safepoint update](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/codegen/maglev-safepoint-table.cc#129))

```cpp
last_updated_safepoint = safepoint_table_builder_.UpdateDeoptimizationInfo(
    deopt_info->deopting_call_return_pc(),
    deopt_info->deopt_entry_label()->pos(), last_updated_safepoint,
    deopt_index);
```

`UpdateDeoptimizationInfo`는 `start`부터 `it->pc == pc`인 entry까지 찾아간다. 여기서 두 field만 갱신하므로 `DefineSafepoint`는 사전에 `P`의 entry를 생성해야만 한다. debug build의 `std::any_of` check도 그 전제를 확인한다. ([`maglev-safepoint-table.cc:123–143`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/codegen/maglev-safepoint-table.cc#123))

```cpp
int MaglevSafepointTableBuilder::UpdateDeoptimizationInfo(int pc,
                                                          int trampoline,
                                                          int start,
                                                          int deopt_index) {
  DCHECK_NE(MaglevSafepointEntry::kNoTrampolinePC, trampoline);
  DCHECK_NE(MaglevSafepointEntry::kNoDeoptIndex, deopt_index);
  auto it = entries_.Find(start);
  DCHECK(std::any_of(it, entries_.end(),
                     [pc](auto& entry) { return entry.pc == pc; }));
  int index = start;
  while (it->pc != pc) ++it, ++index;
  it->trampoline = trampoline;
  it->deopt_index = deopt_index;
  return index;
}
```

`DeoptimizationData`에는 `deopt_index` 순서로 deopt record가 들어간다. `BytecodeOffset`은 lazy deopt가 연결된 현재 call bytecode의 offset이다. 실제 dispatch는 이 offset을 advance하여 다음 bytecode에서 실행을 재개한다. `TranslationIndex`는 frame translation의 start index이고, `Pc`에는 trampoline offset을 쓴다. ( [`maglev-code-generator.cc:1930–1933`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1930) / [lazy-deopt dispatch 선택](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#1405))

```cpp
raw_data->SetBytecodeOffset(i, GetBytecodeOffset(deopt_info->top_frame()));
raw_data->SetTranslationIndex(
    i, Smi::FromInt(deopt_info->translation_index()));
raw_data->SetPc(i, Smi::FromInt(deopt_info->deopt_entry_label()->pos()));
```

### trampoline에서 다음 bytecode로 돌아간다

Maglev frame을 deoptimize할 때 `ActivationsFinder`는 `P`에 해당하는 entry에서 `trampoline_pc`를 읽는다. instruction start를 더한 `new_pc`를 `pc_address()`가 가리키는 saved return slot에 써 두면, builtin이 return할 때 trampoline으로 이어진다. ([safepoint lookup](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#338) / [`deoptimizer.cc:364–369`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#364))

```cpp
if (!it.frame()->InFastCCall()) {
  Address* pc_addr = it.frame()->pc_address();
  Address new_pc = code->instruction_start() + trampoline_pc;
  PointerAuthentication::ReplacePC(pc_addr, new_pc,
                                   kSystemPointerSize);
}
```

trampoline은 deoptimizer entry를 call한다. 그 call의 return address로 `deopt_exit_index_`를 계산한 뒤, 같은 index로 bytecode offset과 frame translation의 start index를 얻는다. `FrameTranslation()`은 translation array 전체이고, `translation_index`는 해당 frame의 translation을 읽기 시작할 index다. ([exit index 계산](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#626) / [`deoptimizer.cc:1151–1155`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#1151))

```cpp
BytecodeOffset bytecode_offset =
    input_data->GetBytecodeOffsetOrBuiltinContinuationId(deopt_exit_index_);
auto translations = input_data->FrameTranslation();
unsigned translation_index =
    input_data->TranslationIndex(deopt_exit_index_).value();
```

frame translation은 slot `S`에서 `r0` value를 꺼낸다. topmost frame의 accumulator는 아래 branch에서 채운다. `return_value_offset() == 0`과 single return value를 검사하는 두 줄이 앞서 기록한 `(0, 1)`을 읽는 부분이다. x64의 `kReturnRegister0`은 `rax`다. deoptimizer entry가 저장한 `rax`의 RegExp object를 accumulator에 넣고 다음 bytecode를 실행한다. ([x64 return register](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/codegen/x64/register-x64.h#270) / [register save](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/builtins/x64/builtins-x64.cc#4733) / [`deoptimizer.cc:1612–1620`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#1612) / [다음 bytecode 선택](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#1405))

```cpp
if (deopt_kind_ == DeoptimizeKind::kLazy &&
    translated_frame->return_value_offset() == 0 &&
    translated_frame->return_value_count() > 0) {
  CHECK_EQ(translated_frame->return_value_count(), 1);
  frame_writer.PushRawValue(input_->GetRegister(kReturnRegister0.code()),
                            "return value 0\n");
} else {
  frame_writer.PushTranslatedValue(value_iterator, "accumulator");
}
```

## RCA {#root-cause}

### `CreateRegExpLiteral`에 없던 lazy-deopt record

취약점의 수정 이전, `CreateRegExpLiteral`의 `kProperties`에는 `Call()`과 `NotIdempotent()`만 존재했다. 전자는 call을 표시하고 후자는 매번 새 object identity를 만든다. 이 조합에서는 `can_lazy_deopt()`와 `can_throw()`가 모두 `false`로 평가된다. `AddNewNode`가 graph builder의 common initialization을 호출해도 이 node에는 `LazyDeoptInfo`와 `ExceptionHandlerInfo`가 생성되지 않았다. ([`maglev-ir.h:5370–5371`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-ir.h#5370) / [node common initialization](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-graph-builder.h#944))

common initialization은 두 hook을 모두 부른 뒤 node를 graph에 넣는다. `AttachLazyDeoptInfo` 안에는 `can_lazy_deopt()` guard가 있고, `AttachExceptionHandlerInfo` 안에는 `can_throw()` guard가 있다. 수정 전에는 두 hook body를 누락한 상태로 call node가 graph에 포함되었다. ([`maglev-graph-builder.h:954–959`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-graph-builder.h#954) / [두 hook의 guard](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-graph-builder.h#981))

```cpp
AttachDeoptCheckpoint(node);
AttachEagerDeoptInfo(node);
AttachLazyDeoptInfo(node);
AttachExceptionHandlerInfo(node);
MarkPossibleSideEffect(node);
AddInitializedNodeToGraph(node);
```

동일 파일 바로 위의 `CreateFunctionContext::GenerateCode`는 `CallBuiltin` 뒤에 `DefineExceptionHandlerAndLazyDeoptPoint(this)`를 직접 호출한다. `CreateRegExpLiteral::GenerateCode`는 `CallBuiltin`에서 끝난다. x64의 `CallBuiltin`을 따라가면 argument preparation과 call emission만 확인 가능한 상태이기 때문에 return PC `P`의 safepoint는 node emitter가 따로 등록해야 했다. ([`CreateFunctionContext`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-ir.cc#3815) / [`CreateRegExpLiteral`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-ir.cc#3840) / [`CallBuiltin` wrapper](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/maglev/maglev-assembler-inl.h#657) / [x64 call emission](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/x64/macro-assembler-x64.cc#2940))

### 누락된 return PC가 `(-1, -1)`를 생성함

`FindEntry`는 optimized frame의 `pc()`를 code offset으로 바꾼다. 먼저 유효한 `trampoline_pc`와 정확히 일치하는 entry를 찾고, 없으면 original return PC가 정확히 일치하는 entry를 찾는다. 두 lookup이 모두 실패해도 함수는 값을 반환하며, 이때 default entry에는 `kNoDeoptIndex`와 `kNoTrampolinePC`가 들어간다. ([trampoline lookup](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/maglev-safepoint-table.cc#51) / [`maglev-safepoint-table.cc:64–81`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/maglev-safepoint-table.cc#64))

```cpp
// Check if the PC is pointing at a trampoline.
if (has_deopt_data()) {
  for (int i = 0; i < length_; ++i) {
    MaglevSafepointEntry entry = GetEntry(i);
    int trampoline_pc = GetEntry(i).trampoline_pc();
    if (trampoline_pc != -1 && trampoline_pc == pc_offset) return entry;
    if (trampoline_pc > pc_offset) break;
  }
}

// Try to find an exact pc match.
for (int i = 0; i < length_; ++i) {
  MaglevSafepointEntry entry = GetEntry(i);
  if (entry.pc() == pc_offset) {
    return entry;
  }
}

// Return a default entry which has no deopt data and no pushed registers.
// This allows us to elide emitting entries for trivial calls.
int deopt_index = MaglevSafepointEntry::kNoDeoptIndex;
int trampoline_pc = MaglevSafepointEntry::kNoTrampolinePC;
uint8_t num_extra_spill_slots = 0;
int tagged_register_indexes = 0;

return MaglevSafepointEntry(pc_offset, deopt_index, num_tagged_slots_,
                            num_untagged_slots_, num_extra_spill_slots,
                            tagged_register_indexes, trampoline_pc);
```

따라서 default entry에는 deopt record도, trampoline을 가리킬 code offset도 없다. 두 field는 uninitialized data가 아니라 의도적으로 지정한 `-1` sentinel이다. `ActivationsFinder`가 trampoline field를 유효한 offset처럼 소비하면 neighboring deopt point가 아니라 `instruction_start()`보다 정확히 한 byte 앞, 즉 `InstructionStream` object 내부의 header 또는 padding을 가리킨다. ([sentinel definition](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/safepoint-table-base.h#22) / [saved-PC consumer](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#338))

### `40a900`은 같은 `Code`의 모든 activation을 deoptimize한다

trigger를 가능하게 한 `40a900`은 한 번도 실행되지 않은 catch block의 machine-code emission을 생략하고, 그 자리에 `HandlerTable::kLazyDeopt`를 기록한다. exception이 처음 이 entry에 도달하면 `OptimizedFrame::LookupExceptionHandlerInTable`이 해당 function의 optimized code를 deoptimization 대상으로 표시한다. ([`40a900` diff](https://chromium.googlesource.com/v8/v8/+/40a900106cc8a285deb73834095efd401fc4491e%5E%21/))

```cpp
int optimized_exception_handler = table.LookupReturn(pc_offset);
if (optimized_exception_handler != HandlerTable::kLazyDeopt) {
  return optimized_exception_handler;
}
Deoptimizer::DeoptimizeFunction(function(), code);
```

`DeoptimizeFunction`은 `marked_for_deoptimization`을 설정하고 function의 feedback vector에서 optimized code를 제거한 뒤 `DeoptimizeMarkedCode`를 호출한다. visitor는 exception을 던진 frame 하나만 보지 않는다. 현재 thread와 archived thread를 모두 순회하므로 같은 `Code` object를 실행 중인 모든 activation의 현재 return PC에 lazy-deopt entry가 있어야 한다. ([exception-handler lookup](https://chromium.googlesource.com/v8/v8/+/bac95ef1259ae5edbe8a25126550234effb96859/src/execution/frames.cc#2804) / [`DeoptimizeFunction`](https://chromium.googlesource.com/v8/v8/+/bac95ef1259ae5edbe8a25126550234effb96859/src/deoptimizer/deoptimizer.cc#466) / [live-activation walk](https://chromium.googlesource.com/v8/v8/+/bac95ef1259ae5edbe8a25126550234effb96859/src/deoptimizer/deoptimizer.cc#379))

```javascript
function F0() {
        if (!new.target) {
          throw 'must be called with new';
        }
        async function f2(a3, a4) {
            a3.constructor;
            const t3 = a3.constructor;
            const v7 = new t3(this, this, f2);
            const v8 = v7.constructor;
            try { new v8(); } catch (e) {}
            /{z}[\cA]a+b|ca{12z}/gmsd;
            (await this).ReferenceError();
            return v8;
        }
        f2(this);
    }
new F0();
```

`F0`을 call할 때마다 새 `f2` closure가 생기지만 이 closure들은 같은 optimized function code를 공유한다. 각 async `f2`는 첫 `await`까지 synchronous하게 실행되고, `new t3(...)` 뒤의 `new v8()`이 더 많은 `F0` 및 `f2` live activation을 중첩한다. recursion이 깊어지면 `CreateRegExpLiteral`이 stack-overflow exception을 던질 수 있으며, 이때 topmost `f2` frame의 saved return PC는 builtin call 직후를 가리킨다. exception unwinding 중 더 아래 `f2`의 `try { new v8(); } catch {}`에 도달하면 한 번도 사용되지 않은 handler의 첫 lookup이 `kLazyDeopt`를 반환한다. `40a900` path는 catch로 control을 넘기기 전에 shared Maglev code를 mark하고 새 stack walk를 시작한다. exception이 전파된 상단 frame은 여전히 RegExp return PC에 있으므로, 누락된 lazy-deopt point의 default entry `(-1, -1)`를 전달받고 saved return PC가 `instruction_start() - 1`로 바뀐다. ([handler state 기록](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/execution/isolate.cc#2028) / [x64 handler transition](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/builtins/x64/builtins-x64.cc#4272))

## Impact analysis {#impact}

### return-PC lookup miss는 `(-1, -1)`을 만든다

lazy deopt에는 interpreter frame을 설명하는 frame translation과 현재 call site의 return PC를 그 translation의 trampoline에 연결하는 mapping이 함께 필요하다. `CreateRegExpLiteral`에는 둘 다 없었다. `FindEntry`는 먼저 현재 PC와 정확히 일치하는 trampoline을 확인하고, 이어 정확히 일치하는 original return-PC entry를 찾는다. RegExp call의 return PC는 어느 쪽에도 없으므로 deopt index와 trampoline offset이 모두 `-1`인 default entry가 반환된다. ([exact-match lookup과 default entry](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/maglev-safepoint-table.cc#51) / [sentinel definition](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/codegen/safepoint-table-base.h#22))

### sentinel은 saved return PC를 instruction body 앞 address로 바꾼다 {#invalid-trampoline}

`ActivationsFinder`는 `trampoline_pc`를 `InstructionStream`의 first instruction을 기준으로 잰 offset으로 해석한다.

```cpp
MaglevSafepointEntry safepoint =
    MaglevSafepointTable::FindEntry(isolate, code, it.frame()->pc());
int trampoline_pc = safepoint.trampoline_pc();

// ...
Address* pc_addr = it.frame()->pc_address();
Address new_pc = code->instruction_start() + trampoline_pc;
PointerAuthentication::ReplacePC(pc_addr, new_pc, kSystemPointerSize);
```

`trampoline_pc == -1`이면 pointer-sized unsigned address arithmetic은 `instruction_start() - 1`을 만든다. `ReplacePC`는 이 값을 `pc_addr`가 가리키는 saved return-PC slot에 쓴다. activation의 saved return PC는 compiler-emitted trampoline 대신 JIT code의 instruction body 바로 앞 byte를 가리킨다. ([`Address` definition](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/include/v8-internal.h#31) / [`trampoline_pc` consumer](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#338) / [saved-PC replacement](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/deoptimizer/deoptimizer.cc#364) / [x64 `ReplacePC`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/execution/pointer-authentication-dummy.h#27))

`InstructionStream::instruction_start()`는 object address에 `kHeaderSize`를 더한 값이다. 따라서 그 앞 byte는 object 밖이 아니라 `InstructionStream` header 또는 alignment padding에 있다. `Code::instruction_start()`가 읽는 Code Pointer Table entry도 같은 `InstructionStream::instruction_start()`로 초기화된다. ([`InstructionStream` layout](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/objects/instruction-stream.h#38) / [`instruction_start()` definition](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/objects/instruction-stream-inl.h#215) / [`Code::instruction_start()`](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/objects/code-inl.h#667) / [entrypoint initialization](https://chromium.googlesource.com/v8/v8/+/6544396d88f03610a3f8128ab24db0bdf814ea08/src/objects/code-inl.h#705))

## Patch analysis {#patch}

### IR property가 frame-reconstruction metadata를 생성한다

fix commit은 node declaration의 `Call()`과 `NotIdempotent()`에 `CanThrow()`를 더한다. [`maglev-ir.h` original diff](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f%5E%21/src/maglev/maglev-ir.h)

```diff
-  static constexpr OpProperties kProperties =
-      OpProperties::Call() | OpProperties::NotIdempotent();
+  static constexpr OpProperties kProperties = OpProperties::Call() |
+                                              OpProperties::NotIdempotent() |
+                                              OpProperties::CanThrow();
```

`CanThrow()`의 definition에는 `| LazyDeopt()`가 있다. 이 bit combination이 `AttachLazyDeoptInfo` guard를 열어 frame state와 result location을 기록하게 한다. [`maglev-ir.h:1189–1191`](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-ir.h#1189)

```cpp
static constexpr OpProperties CanThrow() {
  return OpProperties(kCanThrowBit::encode(true)) | LazyDeopt();
}
```

### builtin call의 return PC를 등록한다

두 번째 변경은 `CreateRegExpLiteral::GenerateCode`가 `CallBuiltin` 직후 `DefineLazyDeoptPoint`를 별도로 호출하도록 한 것이다. 이때 넘기는 `lazy_deopt_info()`는 첫 번째 변경으로 node에 붙은 record다. [`maglev-ir.cc` original diff](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f%5E%21/src/maglev/maglev-ir.cc)

```diff
 void CreateRegExpLiteral::GenerateCode(MaglevAssembler* masm,
                                        const ProcessingState& state) {
   __ CallBuiltin<Builtin::kCreateRegExpLiteral>(
       masm->native_context().object(),              // context
       feedback().vector,                            // feedback vector
       TaggedIndex::FromIntptr(feedback().index()),  // feedback slot
       pattern().object(),                           // pattern
       Smi::FromInt(flags())                         // flags
   );
+  masm->DefineLazyDeoptPoint(lazy_deopt_info());
 }
```

`CanThrow()`만 추가하면 frame state는 생겨도 `P`의 safepoint가 비어 있으므로, `DefineLazyDeoptPoint`는 그 frame state를 `P`에 연결한다. `EmitDeopts`는 해당 safepoint entry에 `deopt_index`와 trampoline offset을 기록함으로써 이 취약점을 수정한다. ([graph-builder construction condition](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-graph-builder.h#982) / [call-site registration](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-assembler.h#803) / [safepoint update](https://chromium.googlesource.com/v8/v8/+/f2c545830d05c69ae79fdffe43f391b87483cb1f/src/maglev/maglev-code-generator.cc#1753))

## Timeline {#timeline}

| date       | record                                                       |
| ---------- | ------------------------------------------------------------ |
| 2024-05-10 | [보고](https://issues.chromium.org/issues/339759428#comment1) |
| 2024-05-16 | [V8 main에 수정 반영](https://chromium-review.googlesource.com/c/v8/v8/+/5544144) |
| 2024-06-04 | [V8 12.6에 backport](https://chromium-review.googlesource.com/c/v8/v8/+/5596527) |
| 2024-07-17 | [V8 12.0 LTS에 backport](https://chromium-review.googlesource.com/c/v8/v8/+/5638177) |
