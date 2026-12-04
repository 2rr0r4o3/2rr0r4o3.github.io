---
layout: post
title: 분석 문서 템플릿
description: 취약점 분석 글의 목차, 버전 표, 코드 블록, 변경 이력 예시.
permalink: /template/
preview: true
contents:
  - id: overview
    title: 개요
  - id: versions
    title: 영향 및 수정
  - id: evidence
    title: 확인 근거
  - id: corrections
    title: 변경 이력
corrections:
  - note: 정정한 내용과 근거를 기록합니다.
---

## 개요 {#overview}

분석 대상과 확인한 결과를 한 문단으로 요약합니다. 확인이 필요한 내용은 따로 표시합니다.

## 영향 및 수정 {#versions}

| 항목 | 기록할 내용 |
| --- | --- |
| 영향 버전 | 확인한 버전과 조건 |
| 수정 버전 | 수정이 포함된 버전 또는 커밋 |
| 공개일 | 권고문 또는 공식 발표가 공개된 날짜 |

## 확인 근거 {#evidence}

출처를 설명하고 필요한 코드나 설정의 변경분을 인용합니다. 아래는 표시 형식 예시입니다.

```diff
- status: unverified
+ status: verified
```
