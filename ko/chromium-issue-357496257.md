---
layout: post
lang: ko
section: V8
title: "Issue 357496257"
description: "Maglev가 Smi로 정확히 표현되는 constant folding 결과를 Float64Constant로 유지한 뒤 fast JSArray::length에 HeapNumber로 기록해 keyed access가 tagged·double backing store 바깥을 읽고 쓰게 된 과정."
date: 2026-12-10 14:38:47 +0900
target: V8 Maglev
permalink: /ko/2026/12/09/chromium-issue-357496257.html
alternate_en: /2026/12/09/chromium-issue-357496257.html
alternate_ko: /ko/2026/12/09/chromium-issue-357496257.html
contents:
  - id: summary
    title: fast array의 Smi length를 차지한 HeapNumber
  - id: background
    title: Smi length와 backing capacity의 결합
  - id: root-cause
    title: 하나의 folding 결과가 Int32와 Float64로 갈라지는 과정
  - id: impact
    title: 손상된 length를 사용하는 keyed access 경로
  - id: patch
    title: constant folding 결과의 Number 정규화
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 357496257
    url: https://issues.chromium.org/issues/357496257
  - title: 최초 JavaScript PoC
    url: https://issues.chromium.org/action/issues/357496257/attachments/58433810
  - title: 회귀 도입 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05
  - title: Smi-exact Float64 folding 회귀 (CL 5756763)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5756763
  - title: 회귀 도입 commit
    url: https://chromium.googlesource.com/v8/v8/+/7e046b32e3f56a40e4600e588ae96ac02aa91b15
  - title: 수정 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6
  - title: Number constant 정규화 (CL 5782329)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5782329
  - title: 수정 commit
    url: https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/LICENSE
---

> [English]({{ '/2026/12/09/chromium-issue-357496257.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 Maglev의 Float64 산술 constant folding에서 발생한다. 산술 folding에 성공하면 결과를 Smi로 정확히 표현할 수 있어도 `Float64Constant`로 남았고, `TryReduceConstructArrayConstructor()`는 이 node를 Int32로 바꿔 0 이상인지 검사하고 elements를 할당하면서도 `BuildAndAllocateJSArray()`에는 원본 node를 `JSArray::length`로 넘겼다. `BuildInlinedAllocation()`이 length field를 HeapNumber로 만드는 동안 backing capacity는 변환된 정수로 정해졌다.

Release build의 keyed access 경로는 압축된 HeapNumber pointer를 untag한 결과와 index를 unsigned로 비교한 뒤 실제 backing store에 접근한다. `HOLEY_SMI_ELEMENTS`는 4-byte tagged slot을 정방향 OOB read하고 Smi를 OOB write하며, `BuildCheckNotHole()` 경로에서 `EnsureType(NodeType::kSmi)`는 읽은 값이 hole이 아닌 HeapObject pointer여도 정적 Smi type을 부여한다. HeapNumber가 아닌 generic HeapObject store는 canonical array를 `HOLEY_ELEMENTS`로 transition할 수 있고, allocation-site feedback도 이 elements kind를 직접 제공한다. 이 4-byte tagged slot은 Smi나 살아 있는 HeapObject의 compressed pointer를 정방향 OOB read/write하며, pointer store는 tagged write-barrier 경로로 들어간다. generic HeapNumber store는 `HOLEY_DOUBLE_ELEMENTS`를 설치해 unboxed 8-byte IEEE 754 `float64`를 정방향 OOB read/write하며, store는 signaling NaN을 quiet NaN으로 바꿔 write barrier 없이 기록한다.

`CL 5756763` (`7e046b32e3f5`)가 Float64 folding을 도입했고, `CL 5782329` (`d1c639cf2b18`)이 영향을 받은 8개 folding call site를 정규화된 Number constant 경로로 바꿨다.

## Background {#background}

### Fast array는 backing capacity 안의 Smi length를 갖는다

`JSArray::length`는 Torque에서 `Number`로 선언되지만, fast array에서는 이 field가 음수가 아닌 Smi이며 `FixedArray` 또는 `FixedDoubleArray` capacity보다 크지 않아야 한다. `LoadFastJSArrayLength()`는 이 invariant를 전제로 field를 `TNode<Smi>`로 읽는다. ([`JSArray` invariant:20–29](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/objects/js-array.h#20) / [`length: Number`:61–66](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/objects/js-array.tq#61) / [`LoadFastJSArrayLength()`:2141–2150](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/codegen/code-stub-assembler.cc#2141))

```cpp
TNode<Smi> CodeStubAssembler::LoadFastJSArrayLength(TNode<JSArray> array) {
  TNode<Number> length = LoadJSArrayLength(array);
  CSA_DCHECK(this, Word32Or(IsFastElementsKind(LoadElementsKind(array)),
                            IsElementsKindInRange(
                                LoadElementsKind(array),
                                FIRST_ANY_NONEXTENSIBLE_ELEMENTS_KIND,
                                LAST_ANY_NONEXTENSIBLE_ELEMENTS_KIND)));
  // JSArray length is always a positive Smi for fast arrays.
  CSA_SLOW_DCHECK(this, TaggedIsPositiveSmi(length));
  return CAST(length);
}
```

### Tagged Number field는 Smi로 표현 가능한 값을 정규화한다

Maglev는 tagged 값이 필요한 시점까지 숫자를 Int32, Uint32, Float64 representation으로 유지한다. `GetTaggedValue()`는 Smi 범위에 드는 `Int32Constant`를 Smi constant로 반환하고, Float64 값은 `Float64ToTagged(kCanonicalizeSmi)`를 거쳐 `-0`을 제외하고 Smi로 정확히 표현할 수 있는 값을 Smi로 만들며 나머지는 HeapNumber로 만든다. ([`GetTaggedValue()`:1436–1485](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/maglev/maglev-graph-builder.cc#1436))

```cpp
if (Int32Constant* as_int32_constant = value->TryCast<Int32Constant>();
    as_int32_constant && Smi::IsValid(as_int32_constant->value())) {
  return GetSmiConstant(as_int32_constant->value());
}

// ...
case ValueRepresentation::kFloat64: {
  return alternative.set_tagged(AddNewNode<Float64ToTagged>(
      {value}, Float64ToTagged::ConversionMode::kCanonicalizeSmi));
}
```

### Array construction은 두 field에 같은 정수를 사용한다

`TryReduceConstructArrayConstructor()`는 컴파일 시점에 확인한 작은 정수를 `BuildElementsArray()`에 넘기고, 같은 정수를 Smi로 만들어 `BuildAndAllocateJSArray()`에 전달한다. 길이를 정적으로 알 수 없는 단일 인자 경로에서는 `AllocateElementsArray`가 length를 Int32로 받고 virtual object materialization이 tagged `JSArray::length`를 채우며, Int32 값 0은 `empty_fixed_array`를 선택하고 0보다 크면서 `JSArray::kInitialMaxFastElementArray`보다 작은 값은 같은 capacity의 `FixedArray`를 할당한다. ([constructor reduction:9920–9988](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/maglev/maglev-graph-builder.cc#9920) / [`BuildAndAllocateJSArray()`:9798–9815](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/maglev/maglev-graph-builder.cc#9798) / [`AllocateElementsArray`:1273–1330](https://chromium.googlesource.com/v8/v8/+/093e5480d6941534c6ad8d6f079bda9553cc2c05/src/maglev/maglev-ir.cc#1273))

## RCA {#root-cause}

### `CL 5756763`은 Smi로 표현 가능한 결과도 Float64 constant로 남긴다

`CL 5756763`은 Float64 단항·이항 연산에 constant folding을 추가했다. 산술 folding에 성공하면 `IsSmiDouble()`이 받아들이는 결과까지 모두 `GetFloat64Constant()`로 반환했다. ([회귀 diff](https://chromium.googlesource.com/v8/v8/+/7e046b32e3f56a40e4600e588ae96ac02aa91b15^!/src/maglev/maglev-graph-builder.cc) / [수정 전 folding:2256–2305](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#2256))

```cpp
case Operation::kAdd:
  return GetFloat64Constant(cst_left.value() + cst_right);
case Operation::kSubtract:
  return GetFloat64Constant(cst_left.value() - cst_right);
case Operation::kMultiply:
  return GetFloat64Constant(cst_left.value() * cst_right);
case Operation::kDivide:
  return GetFloat64Constant(cst_left.value() / cst_right);
// ...
case Operation::kExponentiate:
  return GetFloat64Constant(
      base::ieee754::pow(cst_left.value(), cst_right));
```

### Array reducer가 원본 node와 변환된 값을 분리한다

`TryGetArrayContructorLength()`는 Smi, Int32, Uint32 constant를 처리한다. `Float64Constant`는 `default: return {};`로 빠지지만, `TryGetInt32Constant()`는 Smi로 정확히 표현할 수 있는 값이면 `FastD2I()`로 변환해 받아들인다. ([constructor 함수:9968–9981](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#9968) / [constant 변환:1695–1723](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#1695))

```cpp
std::optional<int> TryGetArrayContructorLength(CallArguments& args) {
  if (args.count() != 1) return {};
  ValueNode* length = args[0];
  switch (args[0]->opcode()) {
    case Opcode::kSmiConstant:
      return length->Cast<SmiConstant>()->value().value();
    case Opcode::kInt32Constant:
      return length->Cast<Int32Constant>()->value();
    case Opcode::kUint32Constant:
      return length->Cast<Uint32Constant>()->value();
    default:
      return {};
  }
}

// ...
return SelectReduction(
    [&](auto& builder) {
      return BuildBranchIfInt32Compare(builder,
                                       Operation::kGreaterThanOrEqual,
                                       args[0], GetInt32Constant(0));
    },
    [&] {
      ValueNode* elements =
          AddNewNode<AllocateElementsArray>({args[0]}, allocation_type);
      return BuildAndAllocateJSArray(initial_map, args[0], elements,
                                     slack_tracking_prediction,
                                     allocation_type);
    },
    // ...
);
```

`BuildBranchIfInt32Compare()` 비교와 `AllocateElementsArray` node는 Int32 input을 요구하므로 입력 변환은 원본 `Float64Constant`에서 동일하게 정규화된 `Int32Constant`를 만든다. 전자는 0 이상인지 검사하고 후자는 fast array의 최대 length를 적용한다. `BuildAndAllocateJSArray()`에는 `args[0]`이 그대로 전달되며, `CreateJSArray()`는 원본 `Float64Constant`를 virtual object의 `JSArray::kLengthOffset`에 쓴다. ([`BuildAndAllocateJSArray()`:9888–9905](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#9888) / [`CreateJSArray()`:11228–11242](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#11228))

### `BuildInlinedAllocation()`이 Float64 field를 HeapNumber로 만든다

`BuildInlinedAllocation()`은 `Float64Constant`가 Smi로 정확히 표현되지 않는다는 기존 invariant를 전제로 이 slot을 `GetTaggedValue()` 대신 `BuildInlinedAllocationForHeapNumber()`로 바로 보내 `Float64ToTagged(kCanonicalizeSmi)` 경로를 우회한다. 이렇게 만든 virtual HeapNumber가 `JSArray::length`가 되며, backing capacity는 앞서 변환한 Int32 값으로 이미 정해진 상태다. ([inlined materialization:11478–11546](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#11478))

```cpp
if (node->Is<VirtualObject>()) {
  VirtualObject* nested = node->Cast<VirtualObject>();
  node = BuildInlinedAllocation(nested, allocation_type);
  vobject->set_by_index(i, node);
} else if (node->Is<Float64Constant>()) {
  node = BuildInlinedAllocationForHeapNumber(
      CreateHeapNumber(node->Cast<Float64Constant>()->value()),
      allocation_type);
} else {
  node = GetTaggedValue(node);
}
```

## Impact analysis {#impact}

### `UnsafeSmiUntag`가 compressed pointer로 경계값을 만든다

`BuildLoadJSArrayLength()`는 기본 `length_type`으로 `NodeType::kSmi`를 선언하고, keyed call site는 JSArray만 넘긴다. 따라서 `GetInt32()`는 `UnsafeSmiUntag`를 선택하고, 압축 pointer를 사용하는 x64 Release build에서 `SmiToInt32()`가 field에 1-bit arithmetic shift를 적용한다. ([기본 length type:2195–2197](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.h#2195) / [`UnsafeSmiUntag`:1503–1512](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-ir.cc#1503) / [x64 `SmiToInt32()`:2400–2408](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/codegen/x64/macro-assembler-x64.cc#2400))

```cpp
ValueNode* BuildLoadJSArrayLength(ValueNode* js_array,
                                  NodeType length_type = NodeType::kSmi);

void UnsafeSmiUntag::GenerateCode(MaglevAssembler* masm,
                                  const ProcessingState& state) {
  Register value = ToRegister(input());
  __ AssertSmi(value);
  __ SmiToInt32(value);
}

void MacroAssembler::SmiToInt32(Register reg) {
  AssertSmi(reg);
  // ...
  if (COMPRESS_POINTERS_BOOL) {
    sarl(reg, Immediate(kSmiShift));
  } else {
    shrq(reg, Immediate(kSmiShift));
  }
}
```

4-GB pointer compression에서 이 field에는 4-byte compressed tagged HeapNumber pointer가 들어 있고, `kHeapObjectTag == 1`이며 `kSmiShift == 1`이다. bit 31이 0이면 `sarl`은 pointer word를 큰 양의 경계값으로 바꾼다. 허용된 index에 4-byte tagged slot과 8-byte double slot의 크기를 각각 곱하면 정방향 byte 범위는 해당 compressed pointer word의 약 2배와 4배가 된다. ([tagged size와 tag:508–519](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/common/globals.h#508) / [Smi와 HeapObject tag:52–90](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/include/v8-internal.h#52))

bit 31이 1이면 `sarl`은 `0xc0000000` 이상의 Int32 bit pattern을 만들고, `kUnsignedLessThan`은 이를 큰 양의 경계값으로 해석한다. 음이 아닌 Int32 index는 4-GB pointer-compression cage 안에서 선택할 수 있는 모든 정방향 offset을 가리킨다.

### Maglev는 backing store에 접근하기 전에 `JSArray::length`를 검사한다

keyed-load builder는 array에서 `JSArray::length`를, plain JSObject에서 backing length를 선택하고 `kUnsignedLessThan` 비교 뒤 load를 발행한다. non-growing keyed-store 경로도 COW 처리와 element store 전에 같은 array-length 비교를 적용한다. ([Maglev load bounds:5435–5450](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#5435) / [Maglev store:5465–5573](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#5465))

```cpp
// TryBuildElementLoadOnJSArrayOrJSObject()
ValueNode* elements_array = BuildLoadElements(object);
ValueNode* index = GetInt32ElementIndex(index_object);
ValueNode* length = is_jsarray ? GetInt32(BuildLoadJSArrayLength(object))
                               : BuildLoadFixedArrayLength(elements_array);
// ...
RETURN_IF_ABORT(TryBuildCheckInt32Condition(
    index, length, AssertCondition::kUnsignedLessThan,
    DeoptimizeReason::kOutOfBounds));
return emit_load();

// TryBuildElementStoreOnJSArrayOrJSObject()
ValueNode* length =
    is_jsarray ? GetInt32(BuildLoadJSArrayLength(object))
               : BuildLoadFixedArrayLength(elements_array);
ValueNode* index = GetInt32ElementIndex(index_object);
// ... non-growing branch ...
RETURN_IF_ABORT(TryBuildCheckInt32Condition(
    index, length, AssertCondition::kUnsignedLessThan,
    DeoptimizeReason::kOutOfBounds));
// ... COW handling ...
if (IsDoubleElementsKind(elements_kind)) {
  AddNewNode<StoreFixedDoubleArrayElement>({elements_array, index, value});
} else {
  BuildStoreFixedArrayElement(elements_array, index, value);
}
```

x64에서 `LoadFixedArrayElement()`는 `LoadTaggedFieldByIndex()`를 거쳐 `FieldOperand()`에 도달하고 `LoadFixedDoubleArrayElement()`는 `FieldOperand()`를 직접 호출하며, 두 경로 모두 backing pointer, index, scale, header size를 전달한다. ([x64 element 연산:364–429](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/x64/maglev-assembler-x64-inl.h#364) / [`FieldOperand()`:1163–1167](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/codegen/x64/macro-assembler-x64.h#1163))

```cpp
void MaglevAssembler::LoadFixedArrayElement(Register result, Register array,
                                            Register index) {
  // ...
  LoadTaggedFieldByIndex(result, array, index, kTaggedSize,
                         FixedArray::kHeaderSize);
}

void MaglevAssembler::LoadFixedDoubleArrayElement(DoubleRegister result,
                                                  Register array,
                                                  Register index) {
  // ...
  Movsd(result,
        FieldOperand(array, index, times_8, FixedDoubleArray::kHeaderSize));
}

inline Operand FieldOperand(Register object, Register index, ScaleFactor scale,
                            int offset) {
  return Operand(object, index, scale, offset - kHeapObjectTag);
}
```

4-GB pointer compression에서 이 operand는 untagged backing base로부터 tagged slot을 `+8 + 4*index`, double slot을 `+8 + 8*index`에서 참조한다. non-growing JSArray 경로는 손상된 object length를 사용하고, grow-mode store는 접근 전에 backing capacity를 다시 읽는다.

AllocationSite의 기본 elements kind를 쓰면 손상된 array는 `HOLEY_SMI_ELEMENTS`이고, allocation-site feedback은 `HOLEY_ELEMENTS`를 제공할 수 있다. Smi로 정확히 표현되는 folding 결과가 0보다 크면 `FixedArray`를 할당하며, allocation-site의 pretenuring 상태가 `AllocationType::kYoung`이면 Young Generation, `AllocationType::kOld`이면 Old Space에 놓인다. 0은 Read-Only Space의 `empty_fixed_array`를 선택하므로 allocation-site 상태가 정방향 접근의 출발점과 뒤이어 나오는 object space를 결정한다. ([allocation-site 사용:10010–10039](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#10010) / [`GetAllocationType()`:4737–4741](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/objects/objects.cc#4737) / [`AllocateElementsArray`:1279–1330](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-ir.cc#1279))

`HOLEY_SMI_ELEMENTS`에서는 `CanTreatHoleAsUndefined(maps) && LoadModeHandlesHoles(load_mode)` 분기가 tagged load를 `BuildConvertHoleToUndefined()`로 보낸다. 그 밖의 경우에는 `BuildCheckNotHole()`이 hole에서 deopt한 뒤 `EnsureType(NodeType::kSmi)`가 결과의 정적 `NodeInfo`를 갱신하므로, hole이 아닌 compressed HeapObject pointer가 Smi type으로 OOB load에서 빠져나올 수 있지만 direct store는 Smi만 받는다. `HOLEY_ELEMENTS` load와 store는 Smi나 살아 있는 HeapObject의 compressed pointer를 다룬다. ([element-load 분기:5399–5430](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#5399) / [`EnsureType()`:3727–3738](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#3727))

HeapObject 값에 write barrier가 필요하면 `BuildStoreFixedArrayElement()`는 `StoreFixedArrayElementWithWriteBarrier` node를 생성한다. 이 node는 slot을 기록한 뒤 elements backing store를 barrier host로 사용하므로, Read-Only `empty_fixed_array`에서는 `POINTERS_FROM_HERE_ARE_INTERESTING`이 꺼져 있고 Young·Old `FixedArray`에서는 generation과 marking page flag에 따라 barrier가 동작한다. ([store 선택:4457–4465](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-graph-builder.cc#4457) / [Maglev barrier:635–647](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/maglev/maglev-assembler.cc#635) / [Read-Only page flag:329–332](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/heap/read-only-spaces.cc#329))

### Generic store는 elements transition 뒤에도 허용된 index를 유지한다

`EmitGenericElementStore()`는 손상된 `LoadFastJSArrayLength()` 결과로 `if_in_bounds`에 들어가 `StoreElementWithCapacity()`를 `kDontChangeLength`와 함께 호출한다. 허용된 index는 그대로 유지되고, `TryRewriteElements()`는 대체 backing store의 크기를 실제 capacity로 정한 뒤 canonical holey source를 같은 holey 계열의 target map으로 바꾼다. ([generic bound:603–635](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/ic/keyed-store-generic.cc#603) / [holey rewrite와 store:290–530](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/ic/keyed-store-generic.cc#290))

```cpp
BIND(&if_in_bounds);
{
  StoreElementWithCapacity(receiver, receiver_map, elements, elements_kind,
                           index, value, context, slow, kDontChangeLength);
}

// TryRewriteElements()
ElementsKind holey_from_kind = GetHoleyElementsKind(from_kind);
ElementsKind holey_to_kind = GetHoleyElementsKind(to_kind);
if (AllocationSite::ShouldTrack(from_kind, to_kind)) {
  TrapAllocationMemento(receiver, bailout);
}
Label perform_transition(this), check_holey_map(this);
TVARIABLE(Map, var_target_map);
// ... packed-map branch ...
BIND(&check_holey_map);
{
  TNode<Object> holey_map = LoadContextElement(
      native_context, Context::ArrayMapIndex(holey_from_kind));
  GotoIf(TaggedNotEqual(receiver_map, holey_map), bailout);
  var_target_map = CAST(LoadContextElement(
      native_context, Context::ArrayMapIndex(holey_to_kind)));
  Goto(&perform_transition);
}
BIND(&perform_transition);
{
  if (IsDoubleElementsKind(from_kind) != IsDoubleElementsKind(to_kind)) {
    TNode<IntPtrT> capacity = LoadAndUntagFixedArrayBaseLength(elements);
    GrowElementsCapacity(receiver, elements, from_kind, to_kind, capacity,
                         capacity, bailout);
  }
  StoreMap(receiver, var_target_map.value());
}

// StoreElementWithCapacity()
static_assert(FixedArray::kHeaderSize == FixedDoubleArray::kHeaderSize);
const int kHeaderSize = FixedArray::kHeaderSize - kHeapObjectTag;
// ... FixedArray backing store ...
TNode<IntPtrT> offset =
    ElementOffsetFromIndex(index, PACKED_ELEMENTS, kHeaderSize);
// ... Smi and existing object-element cases ...
Label transition_to_double(this), transition_to_object(this);
TNode<NativeContext> native_context = LoadNativeContext(context);
Branch(IsHeapNumber(CAST(value)), &transition_to_double,
       &transition_to_object);
BIND(&transition_to_double);
{
  ElementsKind target_kind = update_length == kBumpLengthWithGap
                                 ? HOLEY_DOUBLE_ELEMENTS
                                 : PACKED_DOUBLE_ELEMENTS;
  TryRewriteElements(receiver, receiver_map, elements, native_context,
                     PACKED_SMI_ELEMENTS, target_kind, slow);
  TNode<FixedArrayBase> double_elements = LoadElements(receiver);
  TNode<IntPtrT> double_offset =
      ElementOffsetFromIndex(index, PACKED_DOUBLE_ELEMENTS, kHeaderSize);
  TNode<Float64T> double_value =
      Float64SilenceNaN(LoadHeapNumberValue(CAST(value)));
  StoreNoWriteBarrier(MachineRepresentation::kFloat64, double_elements,
                      double_offset, double_value);
  MaybeUpdateLengthAndReturn(receiver, index, value, update_length);
}

BIND(&transition_to_object);
{
  ElementsKind target_kind = update_length == kBumpLengthWithGap
                                 ? HOLEY_ELEMENTS
                                 : PACKED_ELEMENTS;
  TryRewriteElements(receiver, receiver_map, elements, native_context,
                     PACKED_SMI_ELEMENTS, target_kind, slow);
  Store(elements, offset, value);
  MaybeUpdateLengthAndReturn(receiver, index, value, update_length);
}
```

`StoreElementWithCapacity()`는 hole check를 위해 먼저 해당 index의 tagged slot을 읽는다. `TryRewriteElements()`는 canonical packed 또는 holey source map만 받고, 추적 대상 transition에서는 `TrapAllocationMemento()`를 호출한다. Maglev는 length HeapNumber를 먼저 같은 allocation block에 추가한 뒤 JSArray를 배치하며 `AllocationMemento`를 덧붙이지 않으므로, `TrapAllocationMemento()`가 통과 경로로 들어가 transition이 진행된다. ([`TrapAllocationMemento()`:13424–13507](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/codegen/code-stub-assembler.cc#13424))

object 분기는 기존 `FixedArray`를 재사용한다. 길이가 0인 array는 Read-Only Space의 `empty_fixed_array`를 유지하고, 나머지는 Young 또는 Old backing store에서 시작한다. 큰 index가 허용되면 계산된 slot은 두 출발점 어디서든 writable heap mapping에 놓인다. generic tagged store는 해당 slot에 먼저 기록한 뒤 x64 CSA/Turbofan barrier가 `elements` host page의 `POINTERS_FROM_HERE_ARE_INTERESTING`을 검사하며, Read-Only page에서는 이 flag가 꺼져 있어 `empty_fixed_array`를 기준으로 한 OOB store가 barrier 기록을 건너뛴다. ([x64 barrier:1740–1786](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/compiler/backend/x64/code-generator-x64.cc#1740))

double transition은 capacity가 0인 array의 접근 기준점을 쓰기 가능한 heap으로 옮긴다. `GrowElementsCapacity()`는 pretenuring을 지정하지 않은 기본 flag로 `AllocateFixedArray(PACKED_DOUBLE_ELEMENTS, 0)`을 호출하고, `kDoubleAlignment`를 더해도 Young Generation 할당을 유지한다. Release 경로가 length 0인 8-byte `FixedDoubleArray` header를 receiver에 설치하면 `StoreElementWithCapacity()`는 원래 index로 unboxed 8-byte OOB write를 수행한다. ([`GrowElementsCapacity()`:6150–6179](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/codegen/code-stub-assembler.cc#6150) / [zero-capacity allocation:5064–5119](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/codegen/code-stub-assembler.cc#5064))

`GenericElementLoad()`는 같은 JSArray 경계값을 사용하고, 허용된 index를 `UnsafeLoadFixedArrayElement()` 또는 `LoadFixedDoubleArrayElement()`에 전달한다. Smi와 object 경로는 tagged load를 공유하고, double transition은 unboxed load를 선택한다. ([generic fast-element bounds와 load:2440–2545](https://chromium.googlesource.com/v8/v8/+/cf5523dcc3c7569868adc867c0196e9026bd42f6/src/ic/accessor-assembler.cc#2440) / [중복 보고](https://issues.chromium.org/issues/358437644))

## Patch analysis {#patch}

`CL 5782329`는 `MaglevGraphBuilder::GetNumberConstant(double)`을 추가하고, `TryFoldFloat64UnaryOperationForToNumber()`의 `Operation::kNegate`, `Operation::kIncrement`, `Operation::kDecrement`와 오른쪽 operand가 constant인 binary overload의 `Operation::kAdd`, `Operation::kSubtract`, `Operation::kMultiply`, `Operation::kDivide`, `Operation::kExponentiate`까지 8개 call site를 바꿨다. 실제 코드 변경 범위는 선언부와 이 folding call site들이며, `BuildInlinedAllocation()`은 Float64 representation으로 남은 Number를 기존의 HeapNumber 직접 생성 분기에서 계속 처리한다. ([수정 diff](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9^!/) / [수정된 call site:2256–2311](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/src/maglev/maglev-graph-builder.cc#2256) / [materializer:11519–11553](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/src/maglev/maglev-graph-builder.cc#11519))

```cpp
ValueNode* MaglevGraphBuilder::GetNumberConstant(double constant) {
  if (IsSmiDouble(constant)) {
    return GetInt32Constant(FastD2I(constant));
  }
  return GetFloat64Constant(constant);
}
```

Smi로 정확히 표현되는 folding 결과는 이제 `Int32Constant`로 `TryGetArrayContructorLength()`에 도달하고, 이 함수는 정숫값을 반환한다. `TryReduceConstructArrayConstructor()`는 이어서 `0 <= *maybe_length < JSArray::kInitialMaxFastElementArray`를 검사하며, 범위 안의 값은 known-length 분기로 들어가 `GetSmiConstant(*maybe_length)`를 `JSArray::length`로 전달하고 `BuildElementsArray(*maybe_length)`로 같은 capacity를 만든다. 해당 경계 이상의 음이 아닌 Smi-exact 값은 reducer의 fallback graph로 들어가며, virtual object materialization에서 `GetTaggedValue()`가 원본 `Int32Constant`를 Smi로 정규화한다. 생성된 code가 실행되면 `AllocateElementsArray`가 runtime length를 같은 경계와 비교해 `length >= JSArray::kInitialMaxFastElementArray`에서 할당 전에 deopt한다. 음수는 fallback graph의 `RangeError` 분기로 간다. ([수정된 metadata 전달:9974–10090](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/src/maglev/maglev-graph-builder.cc#9974) / [`GetTaggedValue()`:1447–1450](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/src/maglev/maglev-graph-builder.cc#1447) / [allocation 경계:1296–1301](https://chromium.googlesource.com/v8/v8/+/d1c639cf2b18256a1aea135d5cb210028c00d7a9/src/maglev/maglev-ir.cc#1296))

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2024-08-05 | [보고](https://issues.chromium.org/issues/357496257#comment1) |
| 2024-08-12 | [`CL 5782329` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/5782329) |
