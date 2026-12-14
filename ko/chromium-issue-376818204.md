---
layout: post
lang: ko
section: V8
title: "Issue 376818204"
description: "TurboFan이 super.length의 lookup start object를 String wrapper로 확인한 뒤 별도 receiver를 StringWrapperLength에 넘겨 객체 밖 또는 잘못된 layout에서 읽은 uint32에 string-length range를 부여한 과정."
date: 2026-12-14 15:17:16 +0900
target: V8 TurboFan
permalink: /ko/2026/12/13/chromium-issue-376818204.html
alternate_en: /2026/12/13/chromium-issue-376818204.html
alternate_ko: /ko/2026/12/13/chromium-issue-376818204.html
contents:
  - id: summary
    title: StringWrapperLength에 전달된 검증되지 않은 receiver
  - id: background
    title: 회귀 도입 전 super load의 불변식
  - id: root-cause
    title: lookup_start_object 검사 뒤 receiver 전달
  - id: impact
    title: 잘못된 layout에서 읽은 uint32와 string-length range
  - id: triggers
    title: 서로 다른 wrapper value와 non-wrapper receiver
  - id: patch
    title: lookup_start_object에 load와 type 결합
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 376818204
    url: https://issues.chromium.org/issues/376818204
  - title: 회귀 도입 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8
  - title: String wrapper .length 인라인 도입 (CL 5952845)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5952845
  - title: 수정 직전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d
  - title: V8 main 수정 (CL 5979765)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5979765
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/ffc777e6e135504cfc40e6de04796ed529227c16/LICENSE
---

> [English]({{ '/2026/12/13/chromium-issue-376818204.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 TurboFan이 String wrapper의 `super.length`를 인라인하는 경로에서 발생한다. super load는 `receiver`와 `lookup_start_object`를 분리한다. `lookup_start_object`의 map을 검사해 property를 선택하지만 호출이 전달한 `this`는 별도 `receiver`에 남는다. `BuildPropertyLoad`는 이 `receiver`를 `StringWrapperLength`에 넘겼고 lowering은 입력의 `JSPrimitiveWrapper` 여부를 확인하지 않은 채 고정 offset을 읽었다.

x64 pointer compression에서 이 lowering은 `receiver + 0xc`의 4-byte slot을 tagged `String`으로 읽은 뒤 그 객체의 `+0x8`에서 raw `uint32`를 읽는다. slot이 없는 12-byte `JSObject`에서는 첫 load가 객체 밖의 4-byte 구간을 읽으며 slot 하나가 있는 객체는 `HeapNumber`를 비롯한 non-`String` `HeapObject`를 공급할 수 있다. 이때 `HeapNumber::value_`의 상위 32-bit word가 결과가 된다.

`CL 5952845` (`387e668b7714`)는 `StringWrapperLength`와 잘못된 입력을 도입했다. `CL 5979765` (`ffc777e6e135`)는 입력을 `lookup_start_object`로 바꾸고 검증된 값에 `Type::StringWrapper()`를 부여했다.

## Background {#background}

### `ReduceJSLoadNamedFromSuper`가 두 객체를 분리한다

`CL 5952845`의 부모 revision에서 `ReduceJSLoadNamedFromSuper`는 연산을 공용 named-access reducer에 넘겼다. 이 reducer는 호출의 `this`를 `receiver`로 유지하고 home object의 prototype에서 `lookup_start_object`를 구했다. monomorphic super 분기는 property를 선택하는 `lookup_start_object`의 map만 검사했다. ([`ReduceJSLoadNamedFromSuper`:1868–1876](https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8/src/compiler/js-native-context-specialization.cc#1868) / [`ReduceNamedAccess`:1504–1516](https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8/src/compiler/js-native-context-specialization.cc#1504) / [`BuildCheckMaps`:1589–1597](https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8/src/compiler/js-native-context-specialization.cc#1589))

```cpp
Node* receiver = NodeProperties::GetValueInput(node, 0);
Node* lookup_start_object;
if (node->opcode() == IrOpcode::kJSLoadNamedFromSuper) {
  JSLoadNamedFromSuperNode n(node);
  lookup_start_object = effect =
      BuildLoadPrototypeFromObject(n.home_object(), effect, control);
} else {
  lookup_start_object = receiver;
}

// ...
if (receiver != lookup_start_object) {
  access_builder.BuildCheckMaps(lookup_start_object, &effect, control,
                                access_info.lookup_start_object_maps());
}
```

lookup 결과가 accessor이면 `receiver`를 `this`로 넘기지만 map에 따른 property 탐색은 `lookup_start_object`에서 시작한다. `BuildCheckMaps`가 보장하는 map은 `lookup_start_object`의 map이다.

### `BuildPropertyLoad`는 `receiver`와 `lookup_start_object`가 같을 때만 `receiver`를 읽었다

회귀 전 `LookupSpecialFieldAccessor`는 primitive String map에만 `StringLength` special access를 만들었다. super lookup은 `JSReceiver` 또는 `null`에서 시작하므로 이 special access는 `receiver`와 `lookup_start_object`가 같은 IR value인 일반 named load에서만 생성됐다. ([`LookupSpecialFieldAccessor`:1056–1065](https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8/src/compiler/access-info.cc#1056))

```cpp
} else if (access_info.IsStringLength()) {
  DCHECK_EQ(receiver, lookup_start_object);
  value = graph()->NewNode(simplified()->StringLength(), receiver);
}
```

`IsStringLength()` 분기는 `receiver`에서 읽기 전에 이 전제 조건을 `DCHECK_EQ`로 확인했다. 회귀 전에는 `JSReceiver`에서 시작한 super lookup과 별도 receiver의 fixed-offset load를 결합하는 경로가 없었다. ([`BuildPropertyLoad`:2938–2946](https://chromium.googlesource.com/v8/v8/+/76889e8ec401ab5311bede8ed9271583e592d7f8/src/compiler/js-native-context-specialization.cc#2938))

## RCA {#root-cause}

### `CL 5952845`가 검사하지 않은 `receiver`를 넘긴다

`CL 5952845`는 String wrapper elements kind를 가진 `JSPrimitiveWrapper` map에 `StringWrapperLength` access info를 추가하고 해당 map 집합을 식별하는 `HasOnlyStringWrapperMaps`를 도입했다. ([`CL 5952845` diff](https://chromium.googlesource.com/v8/v8/+/387e668b771473fd4ce969becfc12a15d305a326^!/) / [`LookupSpecialFieldAccessor`:1076–1082](https://chromium.googlesource.com/v8/v8/+/387e668b771473fd4ce969becfc12a15d305a326/src/compiler/access-info.cc#1076) / [`HasOnlyStringWrapperMaps`:44–55](https://chromium.googlesource.com/v8/v8/+/387e668b771473fd4ce969becfc12a15d305a326/src/compiler/property-access-builder.cc#44))

```cpp
} else if (access_info.IsStringWrapperLength()) {
  DCHECK_EQ(receiver, lookup_start_object);
  value = graph()->NewNode(simplified()->StringWrapperLength(), receiver);
}
```

super load의 앞선 monomorphic 분기는 `lookup_start_object`를 검사했다. 새 `BuildPropertyLoad` 분기는 `receiver == lookup_start_object` 전제를 `StringLength`에서 가져왔지만 새 연산자에는 `receiver`를 넣었다. Release build에서는 `DCHECK_EQ`가 빠진다. 검사한 wrapper map으로 specialization을 선택한 뒤 검증되지 않은 `this`를 연산자 입력으로 사용했다. ([`BuildPropertyLoad`:2953–2958](https://chromium.googlesource.com/v8/v8/+/387e668b771473fd4ce969becfc12a15d305a326/src/compiler/js-native-context-specialization.cc#2953))

### `StringWrapperLength`는 검증 없이 두 field를 읽는다

Turboshaft graph builder는 입력을 `JSPrimitiveWrapper`로 취급해 `value`를 `String`으로 읽고 그 결과에 `StringLength`를 만든다. 이 과정에는 map 또는 instance type을 확인하는 연산이 없다. ([`StringWrapperLength`:1769–1774](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turboshaft/graph-builder.cc#1769))

```cpp
case IrOpcode::kStringWrapperLength: {
  V<String> str =
      __ LoadField<String>(Map<JSPrimitiveWrapper>(node->InputAt(0)),
                           AccessBuilder::ForJSPrimitiveWrapperValue());
  return __ StringLength(str);
}
```

`ForJSPrimitiveWrapperValue()`의 base tag는 `kTaggedBase`, offset은 `JSPrimitiveWrapper::kValueOffset`, type은 `Type::NonInternal()`, machine type은 `MachineType::AnyTagged()`다. `ForStringLength()`의 base tag도 `kTaggedBase`이며 offset은 `offsetof(String, length_)`, type은 `kStringLengthType`, machine type은 `MachineType::Uint32()`다. `MachineLoweringReducer`는 후자를 `LoadField<Word32>`로 내린다. ([`ForJSPrimitiveWrapperValue`:632–637](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/access-builder.cc#632) / [`ForStringLength`:876–886](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/access-builder.cc#876) / [`MachineLoweringReducer::StringLength`:2275–2280](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turboshaft/machine-lowering-reducer-inl.h#2275))

## Impact analysis {#impact}

### `StringWrapperLength`가 호환되지 않는 두 객체 layout을 읽는다

기본 4-GB pointer compression에서 tagged word 하나는 4-byte 크기다. `Internals::kJSObjectHeaderSize`는 tagged word 세 개이며 `JSObject::kHeaderSize`는 이 값과 같아야 하므로 header 크기는 `0xc`다. ([`Internals::kJSObjectHeaderSize`:867–883](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/include/v8-internal.h#867) / [`JSObject::kHeaderSize`:912](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/js-objects.h#912))

Torque hierarchy에서 `properties_or_hash`는 `+0x4`, `elements`는 `+0x8`, 첫 in-object field는 `+0xc`에 놓인다. `JSPrimitiveWrapper`는 그 첫 field에 `value`를 추가한다. ([`JSObject`:5–34](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/js-objects.tq#5) / [`JSPrimitiveWrapper::value`:123–125](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/js-objects.tq#123))

| object | 4-GB pointer-compressed layout |
| --- | --- |
| `JSObject` | `+0x0` map, `+0x4` properties/hash, `+0x8` elements; zero-slot의 최소 instance size는 `0xc` |
| `JSPrimitiveWrapper` | `JSObject` header, `+0xc` value; instance size `0x10` |
| `Name` | `+0x0` map, `+0x4` `raw_hash_field_`; base/header size `0x8` |
| `String` | `Name` fields, `+0x8` `length_`; header size `0xc` |
| `HeapNumber` | `+0x0` map, `+0x4..+0xb` unaligned `value_`; instance size `0xc` |

이 revision의 `AccessBuilder`는 `offsetof(Name, raw_hash_field_)` (`+0x4`)와 `offsetof(String, length_)` (`+0x8`)를 사용한다. `HeapNumber::value_`는 `+0x4..+0xb`의 8-byte 영역을 차지한다. ([`Name::raw_hash_field_`:230](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/name.h#230) / [`String::length_`:674](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/string.h#674) / [`HeapNumber::value_`:66](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/objects/heap-number.h#66))

`A`를 receiver 객체의 untagged 시작 주소라고 하자. tagged-base load는 `kHeapObjectTag`를 빼므로 첫 load는 `[A+0xc, A+0x10)`을 읽는다. instance size가 정확히 `0xc`인 zero-slot 객체에서는 4-byte 구간 전체가 객체 할당 범위 밖에 있다. in-object slot 하나가 있는 객체에 tagged pointer `B+1`이 저장돼 있으면 decompression 뒤 두 번째 load가 `[B+0x8, B+0xc)`을 읽는다. ([`LoadOp`:2821–2826](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turboshaft/operations.h#2821))

```text
P = decompress(load_u32((A + 1) + 0xc - 1))
result = load_u32(P + 0x8 - 1)
```

`B`가 `HeapNumber`라면 두 번째 구간은 little-endian `float64`의 상위 32-bit word다. property slot이 가리키는 `HeapNumber::value_`가 `1.5`(bit pattern `0x3ff8000000000000`)이면 두 번째 load는 `String::kMaxLength` `0x1fffffe8`(536,870,888)보다 큰 `0x3ff80000`(1,073,217,536)을 반환한다. raw 결과의 범위는 `0x00000000..0xffffffff`이며 다른 non-`String` heap object에서는 `+0x8`에 놓인 word가 결과가 된다.

### Runtime `uint32`가 compiler range를 벗어난다

`TypeStringWrapperLength`는 operand를 검사하지 않고 `kStringLengthType`을 반환한다. 이 type은 `Range(0, String::kMaxLength)`이며 x64에서 최댓값은 `(1 << 29) - 24`다. ([`TypeStringWrapperLength`:2400–2406](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turbofan-typer.cc#2400) / [`kStringLengthType`:131–133](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/type-cache.h#131) / [`String::kMaxLength`:124–127](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/include/v8-primitive.h#124))

`SimplifiedLowering`은 이 연산자에 `AnyTagged` 입력과 `Word32` 출력을 고정하며 downstream truncation은 clamp나 range check를 추가하지 않는다. Word32 consumer에는 읽은 32-bit 값 전체가 전달된다. tagged use에서는 잘못된 `Signed31` type 때문에 `ChangeInt31ToTaggedSigned`가 선택된다. Turboshaft는 Word32에 32-bit `val << 1`을 적용한다. `0x40000000..0x7fffffff`는 `-0x40000000..-1`의 음수 Smi가 되고 `0x80000000` 이상은 bit 31이 버려지며 bit 30이 결과 Smi의 부호를 정한다. `0x3ff80000`은 같은 양의 Smi로 decode되며 raw tagged word는 `0x7ff00000`이다. ([`SimplifiedLowering` `StringWrapperLength`:3724–3731](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/simplified-lowering.cc#3724) / [`ChangeInt31ToTaggedSigned`:561–574](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/representation-change.cc#561) / [`ConvertUntaggedToJSPrimitiveOp::kSmi`:901–905](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turboshaft/machine-lowering-reducer-inl.h#901))

`NumberCompareTyper`는 operand의 `Min()`과 `Max()`로 비교 결과의 type을 정하고 `ConstantFoldingReducer`는 singleton type을 상수로 바꾼다. 이 연산자에서 나온 `x`에서는 `x > 536870888`이 `536870888 < x`가 되어 `false`로 접힌다. 그러나 앞의 `HeapNumber` 예시는 runtime에서 1,073,217,536을 만든다. ([`NumberCompareTyper`:1331–1359](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turbofan-typer.cc#1331) / [`ConstantFoldingReducer`:50–63](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/constant-folding-reducer.cc#50))

## Trigger mechanics {#triggers}

### Regression test는 서로 다른 두 wrapper를 만든다

수정과 함께 추가된 test는 derived String constructor를 최적화한 뒤 `super.length`를 평가한다. `super()` 뒤 `receiver`는 새 `C1` wrapper이고 lookup은 `String.prototype`에서 시작한다. 두 객체 모두 wrapper지만 specialization을 선택하는 것은 후자의 map이다. 두 객체는 서로 다른 IR value다. ([`regress-376818204.js`:5–18](https://chromium.googlesource.com/v8/v8/+/ffc777e6e135504cfc40e6de04796ed529227c16/test/mjsunit/compiler/regress-376818204.js#5))

```js
// Flags: --allow-natives-syntax

class C1 extends String {
  constructor() {
    super();
    assertEquals(0, super.length);
  }
}

%PrepareFunctionForOptimization(C1);
new C1();

%OptimizeFunctionOnNextCall(C1);
new C1();
```

이 test는 `receiver != lookup_start_object`인 경로를 실행한다. 두 wrapper가 모두 빈 문자열을 감싸므로 취약한 Release 경로와 수정 경로는 각각 0을 반환한다.

### Object literal의 concise method에 non-wrapper `receiver`를 전달한다

object literal의 concise method는 `home`을 `[[HomeObject]]`로 갖는다. `home.__proto__`를 String wrapper로 설정하면 `base`에서 `super.length` lookup을 시작하고 `Function.prototype.call`은 별도 `receiver`를 전달한다. bytecode graph는 receiver와 home object를 별도 입력으로 유지한다. native-context specialization은 prototype을 구한 뒤 그 map을 검사한다. ([`VisitGetNamedPropertyFromSuper`:2059–2068](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/bytecode-graph-builder.cc#2059))

```js
const base = new String("abc");
const home = { __proto__: base, m() { return super.length; } };
const m = home.m;
const receiver = { x: 1.5 };

%PrepareFunctionForOptimization(m);
m.call(receiver);
%OptimizeFunctionOnNextCall(m);
m.call(receiver);
```

in-object field가 하나인 receiver의 `+0xc`에는 tagged `HeapNumber`가 저장된다. 취약한 TurboFan graph는 첫 load로 해당 pointer를 얻고 두 번째 load에서 `0x3ff80000`을 반환한다. 수정된 graph는 `base`의 wrapper를 읽어 `3`을 반환한다.

## Patch analysis {#patch}

### `BuildPropertyLoad`가 검증된 `lookup_start_object`를 사용한다

`CL 5979765`는 `receiver == lookup_start_object` 전제를 제거하고 `StringWrapperLength`에 `lookup_start_object`를 넘긴다. ([`CL 5979765` diff](https://chromium.googlesource.com/v8/v8/+/ffc777e6e135504cfc40e6de04796ed529227c16^!/))

```diff
 } else if (access_info.IsStringWrapperLength()) {
-  DCHECK_EQ(receiver, lookup_start_object);
-  value = graph()->NewNode(simplified()->StringWrapperLength(), receiver);
+  value = graph()->NewNode(simplified()->StringWrapperLength(),
+                           lookup_start_object);
 }
```

### `TypeGuard`가 map 검증 결과를 정적 type에 반영한다

`lookup_start_object_maps()`의 모든 후보가 String wrapper map이면 수정 코드는 super load의 `BuildCheckMaps` 직후 `TypeGuard(Type::StringWrapper())`를 넣는다.

```diff
 access_builder.BuildCheckMaps(lookup_start_object, &effect, control,
                               access_info.lookup_start_object_maps());
+
+if (HasOnlyStringWrapperMaps(broker(),
+                             access_info.lookup_start_object_maps())) {
+  lookup_start_object = effect =
+      graph()->NewNode(common()->TypeGuard(Type::StringWrapper()),
+                       lookup_start_object, effect, control);
+}
```

`ForMapPrototype()`은 `lookup_start_object`에 `Any` type을 부여하고 `BuildCheckMaps`는 effect chain만 진행시킨다. 뒤에 삽입한 `TypeGuard(Type::StringWrapper())`가 verifier에 필요한 type을 가진 새 value를 만든다. 이 output은 guard type을 가지며 verifier는 이를 확인하고 `StringWrapperLength`에 `Type::StringWrapper()` 입력을 요구한다. ([`ForMapPrototype`:819–824](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/access-builder.cc#819) / [`StringWrapperLength`와 `TypeGuard`:1240–1243, 1713–1715](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/verifier.cc#1240))

`SimplifiedLowering`은 guard type으로 input과 output representation을 정한다. 이후 Turboshaft graph builder는 type 전달용 `TypeGuard`를 input에 대응시키고 runtime map 검증은 `CheckMaps`가 맡는다. `CL 5952845`가 함께 도입한 Maglev 경로는 issue 378014582의 `CL 5999580`에서 별도로 수정됐다. ([`SimplifiedLowering` `TypeGuard`:4510–4529](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/simplified-lowering.cc#4510) / [Turboshaft `TypeGuard`:2308–2309](https://chromium.googlesource.com/v8/v8/+/60a12bbd82916ee6d880ad0d696170fe2a84d89d/src/compiler/turboshaft/graph-builder.cc#2308) / [`CL 5999580` diff](https://chromium.googlesource.com/v8/v8/+/151f0c053ed806cc54e6d0f0694d5785026f3097^!/))

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2024-11-01 | [보고](https://issues.chromium.org/issues/376818204#comment1) |
| 2024-11-05 | [`CL 5979765` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/5979765) |
