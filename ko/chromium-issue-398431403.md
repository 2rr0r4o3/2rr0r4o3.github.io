---
layout: post
lang: ko
title: "Issue 398431403"
description: "TypedArray 전용 type 때문에 ObjectIsArrayBufferView가 non-monotonic해져 widened loop 결과가 true에서 false로 바뀌고 wrong-code constant folding까지 이어진 과정."
date: 2026-12-09 00:00:00 +0900
target: V8 TurboFan typer
permalink: /ko/2026/12/09/chromium-issue-398431403.html
alternate_en: /2026/12/09/chromium-issue-398431403.html
alternate_ko: /ko/2026/12/09/chromium-issue-398431403.html
contents:
  - id: summary
    title: TypedArray union을 false로 추론한 transfer function
  - id: background
    title: 보수적인 ArrayBufferView typing
  - id: root-cause
    title: input widening이 true를 false로 좁히는 과정
  - id: impact
    title: singleton false를 소비하는 constant folding
  - id: triggers
    title: predicate 결과를 input으로 돌려보내는 reduceRight
  - id: patch
    title: 모든 ArrayBufferView candidate와의 overlap 검사
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 398431403
    url: https://issues.chromium.org/issues/398431403
  - title: 최초 JavaScript PoC
    url: https://issuetracker.google.com/action/issues/398431403/attachments/63188828
  - title: regression 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2
  - title: TypedArray type 도입 (CL 6212601)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6212601
  - title: exact TypedArray 보정 (CL 6243195)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6243195
  - title: 보고 당시 fix 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d
  - title: V8 main fix (CL 6298237)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6298237
  - title: DataView 후속 fix (CL 6416143)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6416143
  - title: Chrome 135 Beta release
    url: https://chromereleases.googleblog.com/2025/03/chrome-beta-for-desktop-update.html
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779/LICENSE
---

> [English]({{ '/2026/12/09/chromium-issue-398431403.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 TurboFan의 `ObjectIsArrayBufferView` transfer function에서 발생한다. V8은 `TypedArray`를 `OtherObject`에서 분리한 뒤, exact `TypedArray`에는 `true`를 반환하도록 predicate를 바꾸면서 negative test는 `OtherObject` 기준으로 남겨 뒀다. 그 결과 input이 `TypedArray`에서 `TypedArray | true`로 widen되면 output은 singleton `true`에서 singleton `false`로 좁아졌고, typer의 monotonicity invariant가 깨졌다. ([`TypedArray` type 도입](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae%5E%21/src/compiler/turbofan-types.h) / [predicate 일부 보정](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417%5E%21/src/compiler/turbofan-typer.cc))

Release에서 loop-carried 형태는 `UpdateType()`의 unconditional `FATAL`에 도달해 optimization 중 renderer를 종료한다. 반면 acyclic `TypedArray | false` input은 다음 compiler phase까지 진행한다. TurboFan은 이 node에 singleton `false`를 부여하고, `ConstantFoldingReducer`는 predicate를 `false` heap constant로 교체한다. 최적화된 JavaScript는 살아 있는 `TypedArray`에 `false`를 반환하고, 명세상 필요한 `true`를 소비해야 할 branch는 잘못된 edge로 compile된다. ([`UpdateType():437–459`](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turbofan-typer.cc#437) / [`ConstantFoldingReducer`:16–63](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/constant-folding-reducer.cc#16))

`CL 6212601`은 서로 겹치지 않는 `TypedArray` type과 최초의 false typing을 도입했다. `CL 6243195`는 exact input을 보정했지만 보고된 `true`-to-`false` 전이를 만들었다. `CL 6298237`은 `TypedArray`와의 overlap으로 negative result를 판단하게 했고, `CL 6416143`은 이후 `DataView`에 필요한 `OtherObject` overlap을 복구했다. ([`CL 6212601`](https://chromium-review.googlesource.com/c/v8/v8/+/6212601) / [`CL 6298237`](https://chromium-review.googlesource.com/c/v8/v8/+/6298237) / [`CL 6416143`](https://chromium-review.googlesource.com/c/v8/v8/+/6416143))

## Background {#background}

### `ArrayBuffer.isView()`는 pure predicate node로 바뀐다

`JSCallReducer::ReduceArrayBufferIsView()`는 call의 effect와 control input을 제거하고 이를 `ObjectIsArrayBufferView(value)`로 바꾼다. machine lowering은 나중에 value의 map에서 instance type을 읽고, 그 값이 `FIRST_JS_ARRAY_BUFFER_VIEW_TYPE`과 `LAST_JS_ARRAY_BUFFER_VIEW_TYPE` 사이인지 검사한다. 따라서 `JSTypedArray`는 machine value `1`을 만든다. ([call reduction:8340–8347](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#8340) / [instance-type 검사:516–550](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turboshaft/machine-lowering-reducer-inl.h#516))

`CL 6212601` 이전에는 `BitsetType::Lub()`가 `JS_TYPED_ARRAY_TYPE`과 두 DataView instance type을 모두 `OtherObject`로 분류했다. predicate의 transfer function은 input이 이 candidate type과 겹칠 수 없을 때만 singleton `false`를 반환했다. view일 가능성이 있으면 보수적인 `Boolean` type을 반환했다. ([regression 전 object 분류:265–271](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-types.cc#265) / [regression 전 transfer function:721–725](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-typer.cc#721))

```cpp
Type Typer::Visitor::ObjectIsArrayBufferView(Type type, Typer* t) {
  CHECK(!type.IsNone());
  if (!type.Maybe(Type::OtherObject())) return t->singleton_false_;
  return Type::Boolean();
}
```

추론한 type은 node가 runtime에 만들 수 있는 값의 upper bound다. singleton `false`는 모든 실행 결과가 `false`라고 약속하고, `Boolean`은 두 결과를 모두 허용한다. 가능한 input value를 추가하면 output set을 유지하거나 넓힐 수 있지만, 한 singleton을 다른 singleton으로 바꿀 수는 없다.

### `TypePhi()`는 loop value를 union한 뒤 use를 다시 방문한다

`TypePhi()`는 모든 value input을 union한다. `UpdateType()`은 첫 결과를 저장한 뒤 previous type이 current type의 subtype일 때만 이후 결과를 받아들인다. current type이 넓어지면 graph가 fixed point에 도달할 때까지 해당 node의 use를 다시 방문한다. ([`TypePhi():923–929`](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turbofan-typer.cc#923) / [`UpdateType():437–459`](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turbofan-typer.cc#437))

```cpp
if (V8_UNLIKELY(!previous.Is(current))) {
  // ...
  FATAL("UpdateType error for node %s", ostream.str().c_str());
}

NodeProperties::SetType(node, current);
if (!current.Is(previous)) return Changed(node);
```

subtype test는 모든 build configuration에 적용된다. input이 widen된 뒤 transfer function이 node를 좁히면 Release도 `FATAL` path를 실행한다.

## RCA {#root-cause}

### `CL 6212601`이 `JSTypedArray`를 `OtherObject`에서 분리한다

`CL 6212601`은 `TypedArray`에 atomic bit `1 << 35`를 추가했다. `BitsetType::Lub()`는 `JS_TYPED_ARRAY_TYPE`을 이 bit로 mapping하고, `Type::Constant()`는 constant `JSTypedArray`에 이 type을 반환했으며, `TypeJSCreateTypedArray()`도 새 allocation에 이를 사용했다. `TypedArray`와 `OtherObject`는 별개의 atomic bit지만, 둘 다 `DetectableObject` 같은 상위 type에는 포함된다. DataView는 `OtherObject`에 남았다. ([type 정의:143–147, 205–210](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae/src/compiler/turbofan-types.h#143) / [map 및 constant 분류:344–347, 945–947](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae/src/compiler/turbofan-types.cc#344))

```cpp
V(TypedArray,               uint64_t{1} << 35)

// BitsetType::Lub()
case JS_TYPED_ARRAY_TYPE:
  return kTypedArray;
```

바뀌지 않은 `ObjectIsArrayBufferView()`는 exact `TypedArray`가 `OtherObject`와 겹칠 수 없다고 판단해 singleton `false`를 반환했다. 이 commit이 잘못된 type과 wrong-code folding을 도입했다. exact input과 이후 union이 모두 `false`를 만들었으므로 보고된 non-monotonic update는 아직 발생하지 않았다.

### `CL 6243195`는 exact input을 고치고 input widening을 깨뜨린다

`CL 6243195`는 아래 첫 번째 branch를 추가했다. regression test는 constant `Uint8Array`만 다뤘고, 이 값의 exact `TypedArray` type은 새 `true` branch를 탄다. negative branch는 계속 input이 `OtherObject`와 겹치는지 물었다. ([predicate 변경](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417%5E%21/src/compiler/turbofan-typer.cc) / [exact-input regression test](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417/test/mjsunit/compiler/regress-394650781.js#7))

```cpp
Type Typer::Visitor::ObjectIsArrayBufferView(Type type, Typer* t) {
  CHECK(!type.IsNone());
  if (type.Is(Type::TypedArray())) return t->singleton_true_;
  if (!type.Maybe(Type::OtherObject())) return t->singleton_false_;
  return Type::Boolean();
}
```

`TypedArray`에서는 `type.Is(Type::TypedArray())`가 true이므로 결과가 singleton `true`다. `TypedArray | true` union은 더 이상 `TypedArray`의 subtype이 아니다. 두 member 모두 `OtherObject`와 겹치지 않으므로 두 번째 branch는 singleton `false`를 반환한다. input widening이 output을 서로 겹치지 않는 두 singleton type 사이에서 바꿨다.

## Impact analysis {#impact}

### singleton `false`가 실행 가능한 wrong code로 바뀐다

`ObjectIsArrayBufferView`는 pure, eliminatable operator다. typed lowering 중 `ConstantFoldingReducer`는 type이 있는 모든 eliminatable node가 나타내는 constant를 구한다. heap singleton이면 그 heap object를 얻고, `ReplaceWithValue()`가 predicate의 모든 value use를 교체한다. ([pure operator 선언:801–897, 1008–1014](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/simplified-operator.cc#801) / [constant 치환:16–60](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/constant-folding-reducer.cc#16))

```cpp
if (!NodeProperties::IsConstant(node) && NodeProperties::IsTyped(node) &&
    node->op()->HasProperty(Operator::kEliminatable)) {
  Node* constant = TryGetConstant(jsgraph(), node, broker());
  if (constant != nullptr) {
    ReplaceWithValue(node, constant);
    return Replace(constant);
  }
}
```

acyclic graph는 이 consumer에 바로 도달한다. 다음 graph는 처음부터 `TypedArray | false`이므로, predicate가 처음이자 마지막으로 받는 inferred type은 singleton `false`다. `UpdateType()`이 비교할 이전 결과도 없다.

```js
const view = new Uint8Array(8);
function f(select) {
  const value = select ? view : false;
  return ArrayBuffer.isView(value);
}
%PrepareFunctionForOptimization(f);
f(false);
f(true);
%OptimizeFunctionOnNextCall(f);
f(false);
print(f(true));  // false; the unoptimized result is true
```

typed lowering 이후 optimized graph의 return에는 `false` heap constant가 남는다. 같은 node를 condition으로 쓰면 그 condition도 항상 false로 compile된다. 손상된 type은 함수의 return value와 predicate를 사용하는 모든 branch를 제어한다.

### loop 형태는 Release compilation을 종료한다

이슈 attachment는 previous singleton `true`, current singleton `false`인 상태로 `UpdateType()`에 도달한다. `previous.Is(current)`가 실패해 `FATAL`을 호출하며, Release renderer도 같은 path를 실행한다. 제공된 test는 typed lowering이 이 값을 소비하기 전에 TurboFan compilation 중 종료된다. ([최초 보고와 crash state](https://issues.chromium.org/issues/398431403) / [`UpdateType():447–451`](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turbofan-typer.cc#447))

더 넓은 miscompilation window는 V8 main의 `c95eccc3885`부터 `e9c28abfe4d`의 parent까지다. 보고된 loop abort는 `65beb80d9cd`부터 같은 parent까지다. 이 revision들은 V8 13.5 candidate다. Chrome 135.0.7049.3 Beta는 `e9c28abfe4d`의 descendant인 V8 `c6fd6e4a4d5`를 pin했다. 따라서 fix는 3월 5일 Beta 승격과 Stable channel보다 먼저 포함됐다. ([V8 13.5 fix](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779) / [Chrome 135.0.7049.3 `DEPS`:287](https://chromium.googlesource.com/chromium/src/+/refs/tags/135.0.7049.3/DEPS#287) / [Chrome 135 Beta 발표](https://chromereleases.googleblog.com/2025/03/chrome-beta-for-desktop-update.html))

## Trigger mechanics {#triggers}

최초 attachment는 빈 `BigInt64Array`를 원소가 하나인 array에 대한 `reduceRight()` call의 initial accumulator로 전달한다. callback은 array element를 무시하고 `ArrayBuffer.isView(accumulator)`를 반환한다. ([최초 attachment](https://issuetracker.google.com/action/issues/398431403/attachments/63188828))

```js
const v1 = new BigInt64Array();
function f2(a3) {
  return ArrayBuffer.isView(a3);
}
function f6() {
  return ([f6]).reduceRight(f2, v1);
}
f6();
f6();
%OptimizeFunctionOnNextCall(f6);
f6();
```

`ReduceArrayPrototypeReduce()`는 accumulator를 loop `Phi`로 나타낸다. 두 번째 argument로 이 `Phi`를 초기화하고, 현재 accumulator를 callback에 넘긴 뒤 callback result를 다음 iteration으로 돌려보낸다. 원소가 하나인 array도 이 loop 형태의 graph를 만든다. ([initial accumulator:1679–1683](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#1679) / [callback backedge:1714–1742](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#1714))

첫 typer visit에서 backedge에는 type이 없으므로 accumulator `Phi`는 `TypedArray`다. inlined predicate는 singleton `true`가 된다. 이 결과가 backedge에 type을 부여하므로 다음 `TypePhi()` 결과는 `TypedArray | true`다. predicate의 두 번째 visit은 singleton `false`를 반환한다. current `false`가 previous `true`를 포함하지 않으므로 `UpdateType()`은 이 update를 거부한다.

## Patch analysis {#patch}

### negative test가 `TypedArray` overlap을 따른다

`CL 6298237`은 negative test를 `OtherObject` overlap에서 `TypedArray` overlap으로 바꾸고 `reduceRight()` case를 `regress-398431403.js`에 추가했다. exact `TypedArray`는 계속 singleton `true`를 반환한다. `TypedArray | true`는 이제 `Type::Boolean()`에 도달하므로 이전 `true`가 widen된 결과의 subtype이고 fixed-point iteration이 계속된다. ([fix diff](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779%5E%21/src/compiler/turbofan-typer.cc) / [regression test:7–23](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779/test/mjsunit/compiler/regress-398431403.js#7))

```cpp
Type Typer::Visitor::ObjectIsArrayBufferView(Type type, Typer* t) {
  CHECK(!type.IsNone());
  if (type.Is(Type::TypedArray())) return t->singleton_true_;
  if (!type.Maybe(Type::TypedArray())) return t->singleton_false_;
  return Type::Boolean();
}
```

### `DataView`가 `OtherObject` candidate를 다시 더한다

Issue 398431403 fix는 `TypedArray`와 겹치지 않는 모든 type에 `false`를 반환했다. `ArrayBuffer.isView(new DataView(...))`는 `true`지만 DataView는 여전히 `OtherObject`로 분류됐다. `CL 6416143`은 input이 두 representation 중 하나와 겹칠 수 있으면 `Boolean`을 유지하도록 이 별도 regression을 수정했다. ([DataView 분류:269–270](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779/src/compiler/turbofan-types.cc#269) / [`CL 6416143` commit](https://chromium.googlesource.com/v8/v8/+/0a1b49ff47fd22a97a6d42be275e0d50deb879ec))

```cpp
if (type.Is(Type::TypedArray())) return t->singleton_true_;
if (!type.Maybe(Type::TypedArray()) && !type.Maybe(Type::OtherObject())) {
  return t->singleton_false_;
}
return Type::Boolean();
```

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2025-02-03 | [`CL 6212601`이 `TypedArray` type과 최초의 false typing 도입](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae) |
| 2025-02-07 | [`CL 6243195`가 exact input을 보정하고 보고된 non-monotonic 전이 도입](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417) |
| 2025-02-24 | [Issue 398431403 보고](https://issues.chromium.org/issues/398431403#comment1) |
| 2025-02-25 | [`CL 6298237`이 V8 main에 반영](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779) |
| 2025-03-11 | [이슈 기록에서 fix가 이미 M135에 포함됐음을 확인](https://issues.chromium.org/issues/398431403#comment36) |
| 2025-03-31 | [`CL 6416143`이 DataView coverage 복구](https://chromium.googlesource.com/v8/v8/+/0a1b49ff47fd22a97a6d42be275e0d50deb879ec) |
| 2025-06-04 | [이슈 접근 제한 해제](https://issues.chromium.org/issues/398431403#comment37) |
