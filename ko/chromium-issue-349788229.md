---
layout: post
lang: ko
section: V8
title: "Issue 349788229"
description: "Mark-Compact가 weak target의 marking 시점 class를 worklist에 남긴 뒤, always-live replacement를 clear하거나 unmarked non-Map을 Map layout으로 읽은 과정."
date: 2026-12-08 20:12:55 +0900
target: V8 Mark-Compact GC
permalink: /ko/2026/12/07/chromium-issue-349788229.html
alternate_en: /2026/12/07/chromium-issue-349788229.html
alternate_ko: /ko/2026/12/07/chromium-issue-349788229.html
contents:
  - id: summary
    title: target이 바뀌기 전에 분류된 weak slot
  - id: background
    title: worklist 분리 전 weak-reference clearing
  - id: root-cause
    title: 분류한 target보다 오래 남은 worklist membership
  - id: impact
    title: stale non-trivial entry가 Map consumer에 도달하는 과정
  - id: triggers
    title: feedback slot을 in-place로 바꾼 두 경로
  - id: patch
    title: clearing 시점의 target 재검증
  - id: timeline
    title: Timeline
sources:
  - title: Chromium 이슈 349788229
    url: https://issues.chromium.org/issues/349788229
  - title: Chromium 이슈 350256147 (Fixed)
    url: https://issues.chromium.org/issues/350256147
  - title: 최초 JavaScript PoC
    url: https://issuetracker.google.com/action/issues/349788229/attachments/57528461
  - title: PropertyCell JavaScript PoC
    url: https://issuetracker.google.com/action/issues/350256147/attachments/57612396
  - title: regression 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/616c87580c06e76d991c06213530e5ac0043c314
  - title: Weak-reference clearing 분리 (CL 5648710)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5648710
  - title: Weak-reference producer 단순화 (CL 5659831)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5659831
  - title: fix 전 V8 revision
    url: https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377
  - title: V8 main fix (CL 5676327)
    url: https://chromium-review.googlesource.com/c/v8/v8/+/5676327
  - title: V8 source citation license (BSD 3-Clause)
    url: https://chromium.googlesource.com/v8/v8/+/088eb75d704954dba497279d7ed27673fd84a2d4/LICENSE
---

> [English]({{ '/2026/12/07/chromium-issue-349788229.html' | relative_url }}){: hreflang="en" lang="en"}

## Summary {#summary}

취약점은 V8 Mark-Compact의 weak-reference clearing에서 발생한다. incremental marking 중 `ProcessWeakHeapObject()`는 unmarked target을 두 worklist 중 하나에 넣고 host와 slot만 남겼다. mutator는 atomic pause 전에 그 slot을 다시 쓸 수 있었다. consumer는 바뀐 target을 reload했지만 worklist classification은 이전 target을 기준으로 했다.

Release에서 `undefined_map`과 같은 Read-Only replacement는 ordinary mark bit가 설정되지 않아 dead-target path로 들어간다. 이때 live weak edge가 `cleared_weak_ref`로 바뀔 수 있다. non-trivial worklist가 unmarked non-`Map`을 reload하면 같은 stale classification 때문에 그 address가 unchecked `Cast<Map>()`을 통과한다. 이어서 `SpecialClearMapSlot()`은 `PropertyCell`이나 `AccessorPair` 같은 실제 weak handler의 allocation boundary를 넘어 `Map` layout field를 읽는다.

`CL 5648710`은 worklist를 분리하고 marking 시점에 target을 분류했다. `CL 5659831`은 producer predicate만 단순화했고, marking과 clearing 사이의 gap은 그대로 남겼다. `CL 5676327`은 두 consumer가 reload한 target의 liveness를 다시 확인하고, 현재 target이 `Map`일 때만 `Map` 전용 path에 들어가게 했다.

## Background {#background}

### `ProcessWeakHeapObject()`는 liveness가 확정되지 않은 weak target을 보류한다

V8은 feedback, transition, cache pointer를 weak reference로 저장해 target이 collect될 수 있게 한다. regression 전 `ProcessWeakHeapObject()`는 이미 marked 상태인 target을 즉시 기록했다. unmarked target은 `(host, slot)` 형태로 하나의 worklist에 넣어 두고, atomic pause에서 transitive closure가 완성된 뒤 처리했다. ([regression 전 `ProcessWeakHeapObject():85–105`](https://chromium.googlesource.com/v8/v8/+/616c87580c06e76d991c06213530e5ac0043c314/src/heap/marking-visitor-inl.h#85))

incremental marking 중에도 mutator는 공개된 weak slot을 갱신할 수 있다. write barrier는 replacement의 liveness를 유지하지만, 이미 그 slot address를 담고 있는 worklist entry까지 바꾸지는 않는다. 따라서 atomic-pause consumer는 reload한 값을 다시 분류해야 한다.

### Read-Only target은 ordinary marking 없이도 live다

`MarkingState::IsMarked()`는 object address에서 구한 mark bit를 그대로 읽는다. `ShouldMarkObject()`는 Read-Only page를 ordinary marking에서 제외하고, `GetLivenessMode()`는 같은 object를 `kAlwaysLive`로 분류한다. 따라서 ordinary marking은 object가 항상 live인데도 `undefined_map`의 address로 조회한 mark bit를 설정하지 않는다. ([`IsMarked():15–19`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/marking-state-inl.h#15) / [Read-Only liveness:361–399](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/marking-inl.h#361))

기존 `ClearWeakReferences()`는 slot을 reload한 뒤, target이 Read-Only space에 있거나 mark bit가 설정돼 있으면 보존했다. `SpecialClearMapSlot()`도 현재 값에 `IsMap()`을 적용한 뒤에만 호출했다. slot이 갱신되면 consumer의 판단도 새 값에 맞춰 바뀌었다. ([regression 전 `ClearWeakReferences():3573–3597`](https://chromium.googlesource.com/v8/v8/+/616c87580c06e76d991c06213530e5ac0043c314/src/heap/mark-compact.cc#3573))

```cpp
MaybeObjectSlot location(slot.second);
if ((*location).GetHeapObjectIfWeak(&value)) {
  DCHECK(!IsCell(value));
  if (InReadOnlySpace(value) ||
      non_atomic_marking_state_->IsMarked(value)) {
    RecordSlot(slot.first, HeapObjectSlot(location), value);
  } else {
    if (V8_LIKELY(
            !IsMap(value) ||
            !SpecialClearMapSlot(slot.first, Cast<Map>(value), location))) {
      location.store(cleared_weak_ref);
    }
  }
}
```

## RCA {#root-cause}

### `CL 5648710`은 target class를 worklist membership에 남겼다

`CL 5648710`은 pending weak reference를 병렬로 처리하는 trivial worklist와 non-trivial worklist로 나눴다. 이때 producer는 Read-Only target이나 non-`Map`을 trivial로 분류하는 `IsTrivialWeakReferenceValue()`를 사용했다. `ShouldMarkObject()`가 앞에서 Read-Only target을 제외하므로, 실제로 worklist에 들어오는 `Map`은 non-trivial list로, non-`Map`은 trivial list로 향했다. ([`CL 5648710` producer:81–119](https://chromium.googlesource.com/v8/v8/+/739f6d2b1f3350033c24a118b8d98ba6b8bec9a9/src/heap/marking-visitor-inl.h#81))

```cpp
template <typename ConcreteVisitor>
constexpr bool MarkingVisitorBase<ConcreteVisitor>::IsTrivialWeakReferenceValue(
    Tagged<HeapObject> heap_object) {
  return InReadOnlySpace(heap_object) || !IsMap(heap_object);
}

// ...
if (IsTrivialWeakReferenceValue(heap_object)) {
  local_weak_objects_->weak_references_trivial_local.Push(
      std::make_pair(host, slot));
} else {
  local_weak_objects_->weak_references_non_trivial_local.Push(
      std::make_pair(host, slot));
}
```

`CL 5659831`은 중복된 Read-Only test를 없애고 helper를 같은 결과를 내는 `IsMap()` 직접 분기로 바꿨다. ([`CL 5659831` producer:85–115](https://chromium.googlesource.com/v8/v8/+/d321279aff0104ae4ac2c1d11e0a6f6708eb2e83/src/heap/marking-visitor-inl.h#85))

```cpp
if (IsMap(heap_object)) {
  local_weak_objects_->weak_references_non_trivial_local.Push(
      HeapObjectAndSlot{host, slot});
} else {
  local_weak_objects_->weak_references_trivial_local.Push(
      HeapObjectAndSlot{host, slot});
}
```

`CL 5648710`은 `std::make_pair(host, slot)`이 반환한 `std::pair`를 push했다. `CL 5659831`은 `HeapObjectAndSlot`을 `heap_object`와 `slot` field를 가진 POD로 바꾼 뒤 `HeapObjectAndSlot{host, slot}`을 push했다. 두 entry type 모두 분류에 사용한 target을 저장하지 않았다.

### clearing은 이전 target의 class를 그대로 사용했다

두 consumer는 `MaybeObjectSlot`으로 현재 slot을 reload했다. 그러나 Release control flow는 mark bit만 검사했다. trivial consumer는 unmarked replacement를 generic path에서 clear했다. non-trivial consumer는 unmarked replacement를 `Map`으로 간주해 곧바로 `SpecialClearMapSlot()`에 넘겼다. ([fix 전 consumer:3628–3678](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/mark-compact.cc#3628))

```cpp
// ClearTrivialWeakReferences()
if ((*location).GetHeapObjectIfWeak(&value)) {
  DCHECK(!IsCell(value));
  DCHECK(!InReadOnlySpace(value));
  DCHECK(!IsMap(value));
  if (non_atomic_marking_state_->IsMarked(value)) {
    RecordSlot(slot.heap_object, HeapObjectSlot(location), value);
  } else {
    location.store(cleared_weak_ref);
  }
}
```

```cpp
// ClearNonTrivialWeakReferences()
if ((*location).GetHeapObjectIfWeak(&value)) {
  DCHECK(!IsCell(value));
  DCHECK(!InReadOnlySpace(value));
  DCHECK(IsMap(value));
  if (non_atomic_marking_state_->IsMarked(value)) {
    RecordSlot(slot.heap_object, HeapObjectSlot(location), value);
  } else {
    if (V8_LIKELY(!SpecialClearMapSlot(slot.heap_object, Cast<Map>(value),
                                       location))) {
      location.store(cleared_weak_ref);
    }
  }
}
```

어느 worklist든 Read-Only replacement를 reload하면 unset mark bit 때문에 clearing branch로 들어간다. non-trivial entry가 `Map`에서 unmarked non-`Map`으로 바뀌면 replacement의 address가 `Map` 전용 consumer에 전달된다.

## Impact analysis {#impact}

### non-trivial consumer가 replacement를 `Map` layout으로 읽는다

wrong-layout path의 predicate는 세 가지다.

```text
(*location).GetHeapObjectIfWeak(&value) == true &&
    non_atomic_marking_state_->IsMarked(value) == false &&
    IsMap(value) == false
```

consumer는 앞의 두 predicate만 실행하고 세 번째 검사를 빠뜨렸다. Release에서 `Cast<Map>()`은 `UncheckedCast<Map>(value)`를 반환하므로 replacement의 address가 그대로 유지된다. ([`Cast<T>():55–63`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/objects/casting.h#55))

`SpecialClearMapSlot()`은 먼저 `ClearPotentialSimpleMapTransition()`을 호출한다. 이 helper는 host type을 확인하기 전에 `constructor_or_back_pointer()`를 읽는다. host가 `DescriptorArray`면 뒤이어 `is_stable()`도 읽는다. ([fix 전 `SpecialClearMapSlot():3033–3095`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/mark-compact.cc#3033))

```cpp
void MarkCompactCollector::ClearPotentialSimpleMapTransition(
    Tagged<Map> dead_target) {
  DCHECK(non_atomic_marking_state_->IsUnmarked(dead_target));
  Tagged<Object> potential_parent = dead_target->constructor_or_back_pointer();
  if (IsMap(potential_parent)) {
    Tagged<Map> parent = Cast<Map>(potential_parent);
    DisallowGarbageCollection no_gc_obviously;
    if (non_atomic_marking_state_->IsMarked(parent) &&
        TransitionsAccessor(heap_->isolate(), parent)
            .HasSimpleTransitionTo(dead_target)) {
      ClearPotentialSimpleMapTransition(parent, dead_target);
    }
  }
}

void MarkCompactCollector::ClearPotentialSimpleMapTransition(
    Tagged<Map> map, Tagged<Map> dead_target) {
  DCHECK(!map->is_prototype_map());
  DCHECK(!dead_target->is_prototype_map());
  DCHECK_EQ(map->raw_transitions(), MakeWeak(dead_target));
  int number_of_own_descriptors = map->NumberOfOwnDescriptors();
  Tagged<DescriptorArray> descriptors =
      map->instance_descriptors(heap_->isolate());
  if (descriptors == dead_target->instance_descriptors(heap_->isolate()) &&
      number_of_own_descriptors > 0) {
    TrimDescriptorArray(map, descriptors);
    DCHECK(descriptors->number_of_descriptors() == number_of_own_descriptors);
  }
}

bool MarkCompactCollector::SpecialClearMapSlot(Tagged<HeapObject> host,
                                               Tagged<Map> map,
                                               MaybeObjectSlot& location) {
  ClearPotentialSimpleMapTransition(map);

  if (IsDescriptorArray(host)) {
    if (map->is_stable() && FieldType::kFieldTypesCanBeClearedOnGC) {
      location.store(FieldType::None());
    } else {
      location.store(FieldType::Any());
    }
    return true;
  }
  return false;
}
```

4-GB pointer compression에서는 tagged field와 object alignment가 모두 4 bytes다. 40-byte `Map`에서 이 path가 읽는 field의 offset은 다음과 같다. ([`Map` layout:59–77](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/objects/map.tq#59))

| `Map`으로 읽는 field | Byte range | 용도 |
| --- | ---: | --- |
| `bit_field3` | `[12, 16)` | `DescriptorArray` host에서 `map->is_stable()` |
| `constructor_or_back_pointer` | `[20, 24)` | `ClearPotentialSimpleMapTransition()`의 첫 load |
| `instance_descriptors` | `[24, 28)` | parent check를 통과한 뒤 fake target에서 읽음 |
| `transitions_or_prototype_info` | `[36, 40)` | 정상 parent의 `raw_transitions()` |

`PropertyCell`과 `AccessorPair`는 실제 weak non-`Map` IC handler다. `PropertyCell`은 map word와 tagged field 네 개를 가지므로 allocation size는 20 bytes다. `AccessorPair`는 map word, getter, setter로 구성되어 12 bytes다. ([`PropertyCell` layout:6–10](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/objects/property-cell.tq#6) / [`AccessorPair` layout:18–21](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/objects/struct.tq#18))

| Weak handler | Allocation size | `+20` load |
| --- | ---: | --- |
| `PropertyCell` | 20 bytes | `[20, 24)`: 4-byte OOB read |
| `AccessorPair` | 12 bytes | `[20, 24)`: allocation 끝에서 8 bytes 지난 위치부터 읽음 |

`FeedbackVector`나 `WeakFixedArray` host에서 `SpecialClearMapSlot()`은 `+20` load 뒤 `false`를 반환하고, `DescriptorArray` host에서는 `map->is_stable()`까지 진행해 `bit_field3`를 `+12`에서 읽는다.

helper가 더 진행하려면 `+20` word가 `Map`으로 decode되어야 한다. 이 parent는 marked 상태여야 하고, `+36`의 weak `raw_transitions()`가 fake target과 같아야 한다. parent에는 own descriptor가 하나 이상 있어야 하며, descriptor pointer도 fake target의 `+24` word와 같아야 한다. 이 조건을 모두 통과하면 `TrimDescriptorArray()`는 parent가 array를 소유한다고 표시한다. trim count가 양수면 descriptor count를 바꾸고 array를 right-trim한 뒤 enum cache를 줄이고 정렬한다. ([`TrimDescriptorArray():3550–3568`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/mark-compact.cc#3550))

Feedback-vector store는 updating write barrier를 사용한다. `MarkingBarrier::MarkValue()`는 Read-Only value를 받으면 곧바로 반환하므로 `undefined_map`의 mark bit는 설정되지 않는다. `MarkingBarrier::MarkValue()`는 `PropertyCell`과 `AccessorPair` 같은 local writable replacement를 atomic pause 전에 mark하므로 consumer는 `RecordSlot()`을 호출한다. `CloneObject` source, transition target, descriptor field-type slot에는 `Map` target이 들어가고, IC handler path는 `Map`, `PropertyCell`, `AccessorPair`를 받는다. ([`MarkingBarrier::MarkValue():32–63`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/marking-barrier-inl.h#32) / [weak IC handler type:28–35](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/ic/ic-inl.h#28))

### 직접 도달하는 path는 always-live weak edge를 clear한다

V8은 `undefined_map`을 40-byte `Map`으로 allocate한다. `FinalizePartialMap()`은 `constructor_or_back_pointer`를 `null_value`로 초기화한다. `ClearPotentialSimpleMapTransition()`은 `+20`에서 이 값을 읽고 parent `Map`이 아니므로 반환한다. host가 `FeedbackVector`이므로 `SpecialClearMapSlot()`은 `false`를 반환하고 caller가 `cleared_weak_ref`를 저장한다. 모든 field load는 유효한 `Map` allocation 안에서 끝난다. ([`undefined_map` 초기화:319–325, 407–416, 569](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/heap/setup-heap-internal.cc#319))

`undefined_map` rewrite는 live weak edge를 `cleared_weak_ref`로 바꾼다. IC, transition, weak array, map cache reader는 이 sentinel을 인식하고 miss 또는 empty-entry path를 선택한다. 그 결과 아직 live인 feedback과 cache metadata가 사라진다.

## Trigger mechanics {#triggers}

### `CloneObject`가 queued `Map`을 `undefined_map`으로 바꾼다

최초 attachment에서는 같은 `CloneObject` feedback slot에 서로 다른 세 spread source가 차례로 들어간다. ([최초 attachment](https://issuetracker.google.com/action/issues/349788229/attachments/57528461))

```js
function f19(a20, a21) {
  a21++;
  new Float64Array(80911573);
  return { ...a20, c: a21 };
}

f19(f19(255, 255));
class C29 extends f19 {}
new C29();
```

inner call은 `Smi`를 spread하고 slot을 uninitialized 상태로 남긴다. outer call은 inner call이 반환한 object의 writable `Map`을 기록한다. 두 번째 argument가 없으므로 `a21++`은 `NaN`이 되고, field representation이 바뀌면서 기록된 transition target이 deprecated 상태가 된다. 이어 implicit derived constructor가 `undefined`를 spread source로 넘겨 `f19`를 호출한다. `ConfigureCloneObject()`는 deprecated feedback을 보고 같은 primary slot에 weak `undefined_map`을 저장한다. ([`ConfigureCloneObject():946–1015`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/objects/feedback-vector.cc#946))

큰 `Float64Array` allocation은 incremental marking을 진행시킨다. 마지막 call 전에 marker가 writable `Map`을 queue에 넣으면, slot이 바뀐 뒤에도 non-trivial entry가 남아 atomic pause에서 `undefined_map`을 reload한다.

### `StoreIC`가 하나의 handler word를 세 번 바꾼다

이슈 350256147은 named non-keyed `StoreIC`를 사용한다. ([이슈 350256147 attachment](https://issuetracker.google.com/action/issues/350256147/attachments/57612396))

```js
function* f0(root = this, level = 0) {
  let properties = [];
  for (let name of Object.getOwnPropertyNames(root)) {
    desc = Object.getOwnPropertyDescriptor(root, name);
    if (typeof 'object' === 'undefined' || typeof desc.value === 'object') properties.push(name);
  }
  for (let obj_name of properties) {
    let obj = root[obj_name];
    if (obj === root) continue;
    yield* f0(obj, level + 1);
  }
}
function clazz(arg0, arg1, arg2) {
  this.a = arg0;
  this.b = arg1;
  this.c = arg2;
}
function f1(arg) {
  return arg.a;
}
function main() {
  var a = new clazz(1, 2.5, 3);
  var b = new clazz(1.5, 2, 3);
  f1(a);
  for (let _ of f0()) {}
  clazz(b);
  clazz(c);
}
main();
//flags: --jit-fuzzing --stress-incremental-marking
```

`clazz` constructor의 store IC는 먼저 handler word에 weak transition `Map`을 넣는다. `a`와 `b`가 서로 다른 field representation을 만들면서 연결된 receiver map이 deprecated 상태가 된다. `f0()`의 재귀 순회는 `clazz(b)`가 첫 in-place handler rewrite를 수행하기 전에 stress incremental marking을 진행시킨다. `clazz(b)`에서는 global proxy가 `this`가 된다. 아직 global property `c`가 없으므로 `TRANSITION` case가 strong `DataHandler`를 만든다. `UpdatePolymorphicIC()`은 deprecated receiver entry를 제외하고 monomorphic configuration으로 돌아와 같은 handler word를 덮어쓴다. ([`UpdatePolymorphicIC():633–717`](https://chromium.googlesource.com/v8/v8/+/05a90034f3b2922747c5b4b883516c84fc6cc377/src/ic/ic.cc#633))

이 call은 global `c`를 만든다. 다음 `clazz(c)`는 `DATA` case에 도달해 weak `PropertyCell`을 만든다. receiver는 여전히 global-proxy entry와 같으므로 다음 monomorphic update가 같은 word를 다시 쓴다. raw sequence는 `weak Map → strong DataHandler → weak PropertyCell`이다. 마지막 `PropertyCell` store는 marking barrier를 실행하므로 atomic-pause consumer가 marked replacement를 live로 기록한다.

## Patch analysis {#patch}

`CL 5676327`은 분리된 worklist와 병렬 trivial-clearing job을 유지했다. 두 consumer는 이제 reload한 target이 `IsMarked(value) || InReadOnlySpace(value)`이면 보존한다. non-trivial consumer는 `SpecialClearMapSlot()`에 들어가기 전에 `IsMap(value)`도 검사한다. ([fix diff](https://chromium.googlesource.com/v8/v8/+/088eb75d704954dba497279d7ed27673fd84a2d4^!/src/heap/mark-compact.cc))

```cpp
if (non_atomic_marking_state_->IsMarked(value) ||
    InReadOnlySpace(value)) {
  RecordSlot(slot.heap_object, HeapObjectSlot(location), value);
} else {
  if (V8_LIKELY(!IsMap(value) ||
                !SpecialClearMapSlot(slot.heap_object, Cast<Map>(value),
                                     location))) {
    location.store(cleared_weak_ref);
  }
}
```

trivial consumer도 같은 liveness check를 적용한 뒤, 현재 target이 dead면 type과 관계없이 generic weak-edge clearing을 수행한다. trivial entry가 non-`Map`에서 dead `Map`으로 바뀌어도 specialized helper에는 들어가지 않고 clear된다. transition이나 descriptor cleanup이 필요한 slot은 처음부터 weak `Map`을 가지므로 non-trivial worklist에 남는다.

## Timeline {#timeline}

| date | record |
| --- | --- |
| 2024-06-27 | [보고](https://issues.chromium.org/issues/349788229#comment1) |
| 2024-07-04 | [V8 main에 수정 반영](https://chromium-review.googlesource.com/c/v8/v8/+/5676327) |
