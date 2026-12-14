---
layout: post
lang: ko
section: V8
title: "Issue 398431403"
description: "TypedArray 밖이면서 OtherObject와 overlap하지 않는 값을 TypedArray에 합쳤을 때, TurboFan이 union을 singleton false로 추론해 실제 TypedArray의 ArrayBuffer.isView()를 FalseConstant로 치환한 과정."
date: 2026-12-13 14:30:00 +0900
target: V8 TurboFan typer
permalink: /ko/2026/12/09/chromium-issue-398431403.html
alternate_en: /2026/12/09/chromium-issue-398431403.html
alternate_ko: /ko/2026/12/09/chromium-issue-398431403.html
contents:
  - id: summary
    title: TypedArray union의 잘못된 false constant 추론
  - id: background
    title: TypedArray 분리 전 ArrayBufferView type
  - id: root-cause
    title: TypedArray 분리 뒤 남은 OtherObject 검사
  - id: impact
    title: Machine lowering 전에 false를 확정하는 constant folding
  - id: triggers
    title: Acyclic union과 loop-carried widening
  - id: patch
    title: TypedArray와 DataView overlap 검사
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 398431403
    url: https://issues.chromium.org/issues/398431403
  - title: 최초 JavaScript PoC
    url: https://issues.chromium.org/action/issues/398431403/attachments/63188828
  - title: 회귀 도입 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2
  - title: TypedArray type 도입 (CL 6212601)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6212601
  - title: TypedArray 입력 보정 (CL 6243195)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6243195
  - title: TypedArray type 회귀 (Chromium 이슈 394650781)
    url: https://issues.chromium.org/issues/394650781
  - title: 수정 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d
  - title: V8 main 수정 (CL 6298237)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6298237
  - title: DataView 회귀 (Chromium 이슈 406999116)
    url: https://issues.chromium.org/issues/406999116
  - title: DataView 후속 수정 (CL 6416143)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/6416143
  - title: Chrome 135 Beta DEPS
    url: https://chromium.googlesource.com/chromium/src/+/refs/tags/135.0.7049.3/DEPS
  - title: Chrome 137 Stable DEPS
    url: https://chromium.googlesource.com/chromium/src/+/refs/tags/137.0.7151.40/DEPS
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/0a1b49ff47fd22a97a6d42be275e0d50deb879ec/LICENSE
---

> [English]({{ '/2026/12/09/chromium-issue-398431403.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 TurboFan의 `Typer::Visitor::ObjectIsArrayBufferView()`에서 발생한다. `TypedArray`가 `OtherObject`에서 분리된 뒤 transfer function은 `false`를 확정할 때 `OtherObject`와의 overlap만 검사했다. 따라서 `T`가 `TypedArray` 밖의 값을 포함하면서 `OtherObject`와 overlap하지 않으면 `TypedArray | T`에 잘못된 singleton `false`를 부여했고, `TypedArray`에서 이 union으로 widening할 때 monotonicity를 위반했다.

`CL 6212601` (`c95eccc38851`)은 `TypedArray`를 `OtherObject`에서 분리해 잘못된 `false` 추론을 도입했고, `CL 6243195` (`65beb80d9cd6`)는 `TypedArray` subtype만 보정해 보고된 `true`에서 `false`로의 전이를 도달 가능하게 만들었다. `CL 6298237` (`e9c28abfe4d8`)은 negative test를 `TypedArray` overlap 검사로 바꾸면서 `DataView` 회귀를 남겼고, `CL 6416143` (`0a1b49ff47fd`)은 `OtherObject` overlap 검사를 복구했다.

## Background {#background}

### `ReduceArrayBufferIsView()`가 호출을 ArrayBufferView predicate로 낮춘다

회귀 도입 전 `JSCallReducer::ReduceArrayBufferIsView()`는 호출의 effect와 control input을 제거하고 node를 `ObjectIsArrayBufferView(value)`로 바꿨다. Turboshaft는 Smi를 배제한 뒤 map의 instance type을 읽어 `FIRST_JS_ARRAY_BUFFER_VIEW_TYPE`부터 `LAST_JS_ARRAY_BUFFER_VIEW_TYPE`까지의 범위를 검사했다. 따라서 `JSTypedArray`, `JSDataView`, `JSRabGsabDataView`는 모두 `1`을 반환했다. ([`ReduceArrayBufferIsView()`:8326–8333](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/js-call-reducer.cc#8326) / [`ObjectIs(kArrayBufferView)`:485–520](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turboshaft/machine-lowering-reducer-inl.h#485))

`BitsetType::Lub()`은 세 view instance type을 모두 `OtherObject`에 대응시켰다. Typer는 입력 type이 `OtherObject`와 overlap하지 않을 때만 singleton `false`를 반환할 수 있었고, 그 밖의 경우에는 sound over-approximation인 `Boolean`을 유지했다. ([view instance type:269–323](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-types.cc#269) / [`ObjectIsArrayBufferView()`:721–726](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-typer.cc#721))

```cpp
Type Typer::Visitor::ObjectIsArrayBufferView(Type type, Typer* t) {
  CHECK(!type.IsNone());
  if (!type.Maybe(Type::OtherObject())) return t->singleton_false_;
  return Type::Boolean();
}
```

### `TypePhi()`와 `UpdateType()`이 monotonic fixed-point를 강제한다

`TypeOrNone()`은 아직 type이 없는 input을 `None`으로 나타내고, `TypePhi()`는 모든 value input의 union을 구한다. 따라서 loop `Phi`는 초기 input의 type으로 시작한 뒤, 나중 방문에서 backedge input에 type이 생기면 그 type을 합친다. ([`TypeOrNone()`:298–305](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-typer.cc#298) / [`TypePhi()`:922–929](https://chromium.googlesource.com/v8/v8/+/8016fdb13fdb9ba425f2610bdf424921916cffc2/src/compiler/turbofan-typer.cc#922))

```cpp
Type TypeOrNone(Node* node) {
   return NodeProperties::IsTyped(node) ? NodeProperties::GetType(node)
                                        : Type::None();
  }

Type Typer::Visitor::TypePhi(Node* node) {
  int arity = node->op()->ValueInputCount();
  Type type = Operand(node, 0);
  for (int i = 1; i < arity; ++i) {
    type = Type::Union(type, Operand(node, i), zone());
  }
  return type;
}
```

## RCA {#root-cause}

### `CL 6212601`이 `JSTypedArray`를 `OtherObject`에서 분리한다

`CL 6212601`은 atomic bit `1 << 35`를 도입하고, `BitsetType::Lub()`에서 `JS_TYPED_ARRAY_TYPE`을 이 bit에 대응시켰다. `Type::Constant()`는 `JSTypedArray`에 `TypedArray`를 반환하게 되었고, `TypeJSCreateTypedArray()`도 같은 type을 사용했다. ([`CL 6212601` diff](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae^!/) / [`BitsetType::Lub()`:269–347](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae/src/compiler/turbofan-types.cc#269) / [`TypeJSCreateTypedArray()`:1545–1547](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae/src/compiler/turbofan-typer.cc#1545))

```diff
 // turbofan-types.h
+  V(TypedArray,               uint64_t{1} << 35)

 // BitsetType::Lub()
-    case JS_TYPED_ARRAY_TYPE:
     case JS_DATA_VIEW_TYPE:
     case JS_RAB_GSAB_DATA_VIEW_TYPE:
 // ...
+    case JS_TYPED_ARRAY_TYPE:
+      DCHECK(!map.is_callable());
+      DCHECK(!map.is_undetectable());
+      return kTypedArray;

 // Type::Constant()
+  if (ref.IsJSTypedArray()) {
+    return Type::TypedArray();
+  }

 // Typer::Visitor::TypeJSCreateTypedArray()
 Type Typer::Visitor::TypeJSCreateTypedArray(Node* node) {
-  return Type::OtherObject();
+  return Type::TypedArray();
 }
```

`JSDataView`와 `JSRabGsabDataView`는 `OtherObject`에 남았지만, 바뀌지 않은 predicate는 여전히 `OtherObject`와 overlap하지 않으면 `false`라고 판단했다. 따라서 `TypedArray` 입력과 `OtherObject`와 overlap하지 않는 모든 `TypedArray` union은 singleton `false`를 받았다. 입력 type이 넓어져도 출력은 `false`로 유지되어 monotonicity는 지켰지만 soundness를 잃었다. ([바뀌지 않은 predicate:721–726](https://chromium.googlesource.com/v8/v8/+/c95eccc3885171bf857be6acf1779c4aa7a434ae/src/compiler/turbofan-typer.cc#721))

### `CL 6243195`가 `TypedArray` subtype만 보정하고 narrowing 전이를 만든다

`CL 6243195`는 이슈 394650781을 위해 `TypedArray` subtype 결과를 추가하고, 상수 `Uint8Array`를 `regress-394650781.js`에서 검사했다. negative test는 계속 `OtherObject`만 검사했다. ([predicate diff](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417^!/src/compiler/turbofan-typer.cc) / [`TypedArray` 회귀 테스트:7–14](https://chromium.googlesource.com/v8/v8/+/65beb80d9cd6da4cca447a3a8857b59035412417/test/mjsunit/compiler/regress-394650781.js#7) / [이슈 394650781](https://issues.chromium.org/issues/394650781))

```diff
   CHECK(!type.IsNone());
+  if (type.Is(Type::TypedArray())) return t->singleton_true_;
   if (!type.Maybe(Type::OtherObject())) return t->singleton_false_;
```

수정 전 lattice에서 `Boolean`, `Number`, `Null`, `Undefined`, `String`, `Array`는 `TypedArray`, `OtherObject` 어느 쪽과도 overlap하지 않는다. `T`가 `TypedArray` 밖의 값을 포함하면서 `OtherObject`와 overlap하지 않으면 `TypedArray | T`는 더 이상 `TypedArray` subtype이 아니지만 `OtherObject`와도 overlap할 수 없다. transfer function은 `TypedArray`를 singleton `true`로, 그 supertype인 `TypedArray | T`를 singleton `false`로 바꾼다. 반면 `TypedArray | OtherObject`에는 `Boolean`을 반환한다. ([atomic과 composite bitset:113–176](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/turbofan-types.h#113))

## Impact analysis {#impact}

### `ConstantFoldingReducer`가 `FalseConstant`를 만든다

`SimplifiedOperatorGlobalCache`는 `PURE_OP_LIST`의 `ObjectIsArrayBufferView` 항목을 확장해 operator를 `Operator::kPure` 속성으로 생성한다. 이 속성에는 `kEliminatable`이 포함된다. ([`ObjectIsArrayBufferView` 항목:897](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/simplified-operator.cc#897) / [pure operator 생성:1005–1013](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/simplified-operator.cc#1005))

`OperationTyper`는 `singleton_false_`를 JavaScript `false` oddball의 heap constant로 표현한다. `TryGetConstant()`는 이 type을 `JSGraph::ConstantNoHole()`에 넘기고, Boolean oddball case는 canonical `FalseConstant`를 반환한다. `ConstantFoldingReducer::Reduce()`는 predicate의 value 사용처를 그 node로 치환한다. ([`singleton_false_`:17–29](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/operation-typer.cc#17) / [`TryGetConstant()`와 `Reduce()`:16–64](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/constant-folding-reducer.cc#16) / [Boolean oddball 변환:99–116](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-graph.cc#99))

```cpp
Reduction ConstantFoldingReducer::Reduce(Node* node) {
  if (!NodeProperties::IsConstant(node) && NodeProperties::IsTyped(node) &&
      node->op()->HasProperty(Operator::kEliminatable) &&
      node->opcode() != IrOpcode::kFinishRegion &&
      node->opcode() != IrOpcode::kTypeGuard) {
    Node* constant = TryGetConstant(jsgraph(), node, broker());
    if (constant != nullptr) {
      ReplaceWithValue(node, constant);
      return Replace(constant);
    }
  }
  return NoChange();
}
```

`ReduceArrayBufferIsView()`는 `ObjectIsArrayBufferView`를 만드는 유일한 TurboFan producer다. `TypedLoweringPhase`는 `TyperPhase`가 부여한 type이 남아 있는 동안 `ConstantFoldingReducer`를 실행해, 이미 singleton `false` type을 받은 predicate를 모두 치환한다. ([유일한 producer:8340–8347](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#8340) / [`TypedLoweringPhase`:1088–1126](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/pipeline.cc#1088))

이어 loop peeling 또는 loop-exit elimination이 실행된다. 기본으로 활성화된 `LoadEliminationPhase`는 `TypeNarrowingReducer` 다음에 `ConstantFoldingReducer`를 등록해 loop phase 뒤에 남은 singleton `false` predicate를 치환하며, `data->DeleteTyper()`는 escape analysis와 simplified lowering보다 먼저 호출된다. ([load-elimination reducer:1265–1307](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/pipeline.cc#1265) / [phase와 typer 수명:1976–2012](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/pipeline.cc#1976) / [기본 flag:1397–1399](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/flags/flag-definitions.h#1397))

`TypeNarrowingReducer::Reduce()`는 비교, guard, 수치 연산, `SameValue`, `ToBoolean`만 처리하므로 `ObjectIsArrayBufferView`는 기본 `NoChange()` 경로를 따른다. Simplified lowering에서 `RepresentationSelector::RetypeNode()`는 `UpdateFeedbackType()`을 호출한다. 이 함수의 switch에는 `kObjectIsArrayBufferView` case가 없으므로 기본 경로가 첫 방문에서 기존 `NodeProperties` type을 feedback에 복사하고 재방문에서는 그대로 유지한다. 이어 `VisitNode()`는 `AnyTagged` input과 `Bit` 결과 representation만 부여한다. 이 predicate는 이미 `FalseConstant`로 바뀌었으므로 runtime value와 static type이 모두 `false`이며, 피연산자의 다른 사용처는 producer가 부여한 type을 유지한다. ([`TypeNarrowingReducer::Reduce()`:22–68](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/type-narrowing-reducer.cc#22) / [`RetypeNode()` / `UpdateFeedbackType()`:550–556, 682–692](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/simplified-lowering.cc#550) / [representation 선택:4283–4287](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/simplified-lowering.cc#4283))

### `FalseConstant`가 `Return`과 `IfFalse`에 도달한다

`Return`이 predicate를 직접 사용하면 치환된 node가 JavaScript `false`로 반환된다. 조건 분기에서는 `TypedOptimization`이 Boolean input의 `ToBoolean`을 제거하고, `CommonOperatorReducer::DecideCondition()`이 false heap constant를 읽는다. `ReduceBranch()`는 `IfTrue`를 `Dead`로 바꾸고 `IfFalse`를 기존 control에 연결한다. ([`ReduceToBoolean()`:800–805](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/typed-optimization.cc#800) / [`DecideCondition()`:69–91](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/common-operator-reducer.cc#69) / [`ReduceBranch()`:129–145](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/common-operator-reducer.cc#129))

```cpp
Decision const decision = DecideCondition(cond, branch_semantics);
if (decision == Decision::kUnknown) return NoChange();
Node* const control = node->InputAt(1);
for (Node* const use : node->uses()) {
  switch (use->opcode()) {
    case IrOpcode::kIfTrue:
      Replace(use, (decision == Decision::kTrue) ? control : dead());
      break;
    case IrOpcode::kIfFalse:
      Replace(use, (decision == Decision::kFalse) ? control : dead());
      break;
    default:
      UNREACHABLE();
  }
}
return Replace(dead());
```

컴파일 과정은 predicate 결과와 그 결과에 의존하는 control edge를 `false`로 확정한다. 런타임에 실제 `JSTypedArray`가 들어오면 코드는 `false`를 반환하거나 false 분기를 실행한다. Loop backedge를 거치는 형태는 더 이른 fixed-point 경계에 도달한다. 두 번째 predicate type이 `previous.Is(current)`를 위반하면 `UpdateType()`은 `TyperPhase`에서 `FATAL`을 실행하고, `TypedLoweringPhase`는 시작되지 않는다.

## Trigger mechanics {#triggers}

### Acyclic `Phi(TypedArray, false)`가 첫 typer 방문에서 singleton `false`를 받는다

최상위 `const view`는 immutable `JSLoadContext`로 읽힌다. `JSContextSpecialization::ReduceJSLoadContext()`는 이 load를 `JSTypedArray` heap constant로 치환하고, 조건식의 merge는 `Phi(TypedArray, false)`를 `ObjectIsArrayBufferView`에 넘긴다. ([`ReduceJSLoadContext()`:210–245](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-context-specialization.cc#210))

```js
const view = new Uint8Array(1);
function inner(select) {
  return ArrayBuffer.isView(select ? view : false);
}
const call = inner.bind(undefined);
for (let i = 0; i < 200_000; ++i) {
  call((i & 1) === 0);
}
console.log(inner(true));  // false on affected V8
```

`inner.bind()`는 최상위 loop가 OSR을 거치는 동안 `inner`를 별도의 hot target으로 유지한다. argument를 교대로 넘겨 양쪽 분기를 모두 실행한다. Typer는 첫 방문부터 `TypedArray | false`를 보고 predicate에 singleton `false`를 부여한 뒤 constant-folding 경로로 보낸다.

### `reduceRight()`가 singleton `true`를 다음 accumulator type으로 보낸다

최초 첨부 파일은 원소 하나짜리 배열의 `reduceRight()`에 빈 `BigInt64Array`를 initial accumulator로 넘긴다. callback은 `ArrayBuffer.isView(a3)`를 반환한다. intrinsic을 사용하려면 `--allow-natives-syntax`가 필요하고, `--jit-fuzzing`은 lazy feedback allocation을 꺼 두 번의 호출만으로 callback에 feedback이 생기게 한다. ([최초 첨부 파일](https://issues.chromium.org/action/issues/398431403/attachments/63188828) / [`--jit-fuzzing` 설정:984–1003](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/flags/flag-definitions.h#984))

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

`ReduceArrayReduceRight()`는 방향을 `kRight`로 지정해 공통 구현인 `ReduceArrayPrototypeReduce()`를 호출한다. `ForBuilder1::Value()`는 원소가 하나인 receiver에도 accumulator loop `Phi`를 만든다. initial edge는 `TypedArray`를, callback 결과의 backedge는 singleton `true`를 전달한다. 다시 방문하면 `TypePhi()`가 accumulator를 `TypedArray | true`로 넓히고 predicate는 singleton `false`로 좁아진다.  ([`ReduceArrayReduceRight()`:3657–3667](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#3657) / [`ReduceArrayPrototypeReduce()`:1679–1742](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#1679) / [`ForBuilder1::Value()`:307–335](https://chromium.googlesource.com/v8/v8/+/e3b5497f295f16fb79bdcbc34b62d47fbca7ae5d/src/compiler/js-call-reducer.cc#307))

## Patch analysis {#patch}

### `CL 6298237`이 `false` 반환 전에 `TypedArray` overlap을 검사한다

`CL 6298237`은 `src/compiler/turbofan-typer.cc`를 수정하고 loop case를 담은 `regress-398431403.js`를 추가했다. ([수정 diff](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779^!/) / [회귀 테스트:7–23](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779/test/mjsunit/compiler/regress-398431403.js#7))

```diff
-  if (!type.Maybe(Type::OtherObject())) return t->singleton_false_;
+  if (!type.Maybe(Type::TypedArray())) return t->singleton_false_;
```

`TypedArray | T`가 `TypedArray`와 overlap하면 함수는 `Boolean`을 반환해 singleton `true`였던 결과를 `Boolean`으로 넓힌다. 그러나 `JSDataView`와 `JSRabGsabDataView`는 계속 `OtherObject`에 속했고 둘 다 `TypedArray`와 overlap하지 않았다. 새 negative test는 이 두 runtime view를 singleton `false`로 분류해 이슈 406999116을 만들었다. ([DataView instance type:269–322](https://chromium.googlesource.com/v8/v8/+/e9c28abfe4d8f4c86c15d0280645bc95cbae9779/src/compiler/turbofan-types.cc#269) / [이슈 406999116](https://issues.chromium.org/issues/406999116))

### `CL 6416143`이 `TypedArray`와 `OtherObject` overlap을 함께 검사한다

`CL 6416143`은 `src/compiler/turbofan-typer.cc`를 수정하고, 최적화된 `DataView`를 검사하는 `regress-406999116.js`를 추가했다. ([후속 수정 diff](https://chromium.googlesource.com/v8/v8/+/0a1b49ff47fd22a97a6d42be275e0d50deb879ec^!/) / [`DataView` 회귀 테스트:7–14](https://chromium.googlesource.com/v8/v8/+/0a1b49ff47fd22a97a6d42be275e0d50deb879ec/test/mjsunit/compiler/regress-406999116.js#7))

```diff
-  if (!type.Maybe(Type::TypedArray())) return t->singleton_false_;
+  if (!type.Maybe(Type::TypedArray()) && !type.Maybe(Type::OtherObject())) {
+    return t->singleton_false_;
+  }
```

최종 transfer function은 `TypedArray` subtype에 singleton `true`를 반환하고, `TypedArray`와 `OtherObject` 양쪽 모두와 overlap하지 않는 type에만 singleton `false`를 반환하며, 그 밖에는 `Boolean`을 반환한다. `TypedArray` subtype에 `TypedArray` 밖의 type을 합치면 `type.Maybe(Type::TypedArray())`가 계속 참이므로 singleton `true`가 `Boolean`으로 넓어진다. 두 type 모두와 overlap하지 않던 입력에 `TypedArray`나 `OtherObject`를 합치면 singleton `false`가 `Boolean`으로 넓어진다.

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2025-02-24 | [보고](https://issues.chromium.org/issues/398431403#comment1) |
| 2025-02-25 | [`CL 6298237` V8 main에 반영](https://chromium-review.googlesource.com/c/v8/v8/+/6298237) |
