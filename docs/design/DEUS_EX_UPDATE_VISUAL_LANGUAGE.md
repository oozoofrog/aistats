# Deus Ex Update 전환효과 시각언어 v1.0 — 코어 카트리지 교체 베이 (Core Cartridge Service Bay)

> **상태**: 기획 확정 (v1.0 · 사용자 3대 설계 선택 승인 완료, 구현 전 설계 규격)  
> **확정 사양**:
> - **A1 · 베이 개방**: 사분면 가이드 레일 외곽 슬라이드 도킹 (9종 칩 다이 `scale == 1.0` 실물 크기 유지)
> - **A2 · 카트리지 등장**: 7엽 황동 조리개 개방(`HistoryShutter`) + 깊은 소켓 후면(`-Z`) 리드스크루 수직 상승(Z-Lift)
> - **A3 · 검증·정지 연출**: 풀 메커니컬 검인 (4개 관절 암 순차 볼트 체결 + 탄도 반동 + `offline` 비상 브레이크 폴 체결)
> **연계 규격**:
> - 메인 ↔ HUD 변신 v2: [`DEUS_EX_TRANSFORMER_VISUAL_LANGUAGE.md`](DEUS_EX_TRANSFORMER_VISUAL_LANGUAGE.md)
> - 숫자 변경 물리 v1.0: [`DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md`](DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md)

---

## 1. 기존 `HistoryExchange` 구현 진단 및 폐기 목록 (Banned Legacy Patterns)

기존 `HistoryPlacement` / `HistoryExchange` (`Sources/CydeckMenu/HistoryDrive.swift`, `HistoryExchange.swift`)에 남아 있던 아래 비물리적 표현은 Transformer v2·Numeric v1.0과 동일한 기계 원칙에 따라 **전면 폐기(`MUST NOT`)**한다.

| 폐기 항목 | 기존 코드 위치 및 문제점 | v1.0 물리적 대체 원칙 (`MUST`) |
|---|---|---|
| **카트리지 `scale(0 → 1)` 팝인** | `HistoryPlacement.corePose`: `scale: SIMD3(e, e, 1)`로 코어가 0에서 팽창 등장 | 카트리지는 전 구간 **`scale == .one` (1:1 실물 크기)** 유지. 7엽 조리개가 열리면 후면 깊은 슬롯(`z = -48`)에서 전면(`z = +24`)으로 **수직 Z-리프트 상승**하며 드러난다. |
| **링크·칩의 비물리적 축소 (`scale < 1`)** | `HistoryPlacement.linkageMount` (`scale = 0.28`), `transform(_:_:)` (`0.62`, `0.81`, `verticalFit`), `carriage(gears: true)` (`magnification`) | 모든 강체(칩 다이 9종, 16핀, 링크 암 4개, 9열 드럼)는 **`scale == .one`** 유지. 공간 확보는 **사분면 레일 슬라이드·외곽 파킹 도크·깊이 격납(`-Z`)**으로만 수행한다. |
| **칩·핀의 허공 자유 비행** | `HistoryPlacement.transform(_:_:)`에서 소켓을 떠난 칩이 임의 포물선(`lift = 4t(1-t)`)과 요/피치 회전으로 공중 비행 | 9종 칩 다이와 16핀은 **사분면 황동 가이드 레일(상·하·좌·우 직교/대각 슬롯)**에 밀착한 **구속 1축·2축 슬라이드**로만 외곽 파킹 도크까지 이동한다. |
| **레이어 `opacity` 페이드 등장/소멸** | `his.update.links.mount`, `his.update.register.mount`, `his.update.carriage.hinges.mount`의 `opacity: 0 → 1` 페이드 및 즉시 컷 진입 | `opacity`로 기계 부품을 생성·소멸시키지 않는다. 진입·이탈 시 상·하단 외피 개방(경첩 플립)과 **후면 슬롯(`-Z`) 텔레스코핑 인출·수납**으로 물리적 차폐(Depth Buffer)만 사용한다. |
| **정적인 `offline` 정지** | `paused == true` 시 프레임만 정지하여 멈춘 원인이 불명확 | 네트워크 중단(`offline`) 시 **구동 클러치 이격 + 비상 브레이크 폴 `14°` 래칫 체결 + 감속 반동 정지**로 기계적 제동 상태를 즉시 인지시킨다. |

---

## 2. 핵심 물리 구조: 교체 베이(Service Bay) 3계층 깊이 설계

모든 부품은 **단일 Orthographic/Perspective `Viewport3D` + Depth Buffer** 안에서 겹침·Z-파이팅 없이 실물 치수로 공존한다.

```mermaid
flowchart TB
    subgraph L1["전면 외피 & 사분면 도크 계층 (z = +8 .. +36)"]
        D_Chips["9종 칩 다이 & 16핀 (4방향 가이드 레일 슬라이드 → 외곽 파킹 도크)"]
        D_Pawls["4개 검증 관절 암 · 폴 조 (HistoryLinkage · 노치 볼트 체결)"]
        D_Cart["새 버전 황동 카트리지 (v1.x.x 각인 · 36T 구동기어 · 18T 에스케이프먼트)"]
    end

    subgraph L2["조리개 셔터 & 계량 계층 (z = -18 .. +6)"]
        M_Iris["7엽 황동 조리개 셔터 (HistoryShutter · 비대칭 7캠 순차 개폐)"]
        M_Reg["9열 10진 바이트 드럼 레지스터 (HistoryFigureBank · 75% 제네바 캐리)"]
        M_Shuttle["좌·우 비대칭 셔틀 & 가이드 레일 (HistoryCouplings · 랙 피치 직결)"]
        M_Keys["하단 4개 기계식 검증 키캡 (SHA-256 · DMG · Cydeck.app · Gatekeeper)"]
    end

    subgraph L3["후면 격납 베이 & 구동 스파인 (z = -56 .. -24)"]
        B_Bay["카트리지 수직 리드스크루 엘리베이터 (z = -48 대기 → +24 상승)"]
        B_Brake["비상 브레이크 래칫 폴 & 클러치 (offline 시 즉시 체결)"]
        B_Case["좌측 수직 랙 스파인 · 상시 구동 기어열 (HistoryCase / HistoryGearTrain)"]
    end

    D_Chips -. "외곽 파킹 시 개방" .-> M_Iris
    M_Iris -. "7엽 개방 시 노출" .-> B_Bay
    B_Bay -. "다운로드 50~100% 상승" .-> D_Cart
    D_Pawls -. "검증 4단계 순차 타격" .-> D_Cart
```

---

## 3. Update 6단계 물리 시퀀스 문법 (`UpdateNotice.Phase` 1:1 매핑)

> **원칙**: 실제 관측된 진행률(`receivedBytes` / `transferPercent` / `inspection`)만이 기계적 스톱(Mechanical Stop)을 전진시킨다. 느린 네트워크에서 연출이 앞서가거나 완료를 위조하지 않는다.

### Phase 0 → 1 — 진입 & 서비스 베이 개방 (`checking` / `available`, `spread: 0.00 → 0.25`)
1. **외피 개방 (`checking`)**:
   - 라이브 메인/HUD 보드에서 즉시 컷 전환하지 않는다.
   - 상·하단 일반 텔레메트리 외피가 Transformer v2 `S2 (.hingedFlap)` 경첩 언어로 접혀 후면으로 수납되며, 그 뒤에 감춰져 있던 **사분면 가이드 레일·9열 바이트 레지스터 베이·좌우 셔틀 가이드**가 전면으로 드러난다.
   - 16개 보드 잠금 핀이 바깥쪽 → 안쪽 순으로 후퇴 해제(`0.14s`).
2. **사분면 외곽 슬라이드 도킹 (`available`)**:
   - 중앙 보드 9종 칩 다이(`CPU`, `GPU`, `MEM`, `SSD`, `NET`, `BAT`, `Fan`, `P/E Cluster`)가 **`scale == 1.0` 실물 크기 그대로** 4방향 황동 가이드 레일을 따라 외곽 서비스 파킹 도크까지 슬라이드 이동 후 기계식 도크 래치에 안착(`CLUNK`).
   - 중앙 7엽 황동 조리개 셔터(`HistoryShutter`)와 36T 원동기 링이 시야 중앙에 완전히 개방된다.
   - `9열 바이트 레지스터`는 후면 슬롯(`z = -44`)에서 상단 베경 레일을 타고 전면 계량 위치(`z = -12`)로 1:1 인출된다(페이드 없음).

### Phase 2 — 전송 & 카트리지 Z-리프트 (`downloading 0% → 100%`)
실제 수신 바이트 비율 `p = receivedBytes / totalBytes`에 엄격히 구속되는 2막 구성:

- **전반부 (`p = 0% → 50%` — 조리개 개방 & 링크 암 전개)**:
  1. 7엽 황동 조리개 셔터(`HistoryShutter`)의 7개 비대칭 캠 베인이 시계방향 시차(`lag = i × 0.052`)로 회전 개방하며 중앙 원형 리프트 샤프트를 연다.
  2. 4개 관절 암(`HistoryLinkage`)의 어깨 축(`axle`) → 손목(`wrist`)이 순차 전개되어 카트리지 대기 위치 외곽에 포진한다.
  3. 좌·우 셔틀(`HistoryCouplings`)이 톱니 랙 피치와 무슬립으로 맞물려 반대 방향 스트로크를 시작한다.
  4. **9열 바이트 드럼(`HistoryFigureBank`)**이 `DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md` v1.0 물리(부호 방향 회전, `75%` 제네바 캐리, 붉은 캐리 레버 `18°` 타격, 상단 황동 폴 `14°` 킥)로 수신/잔여/합계 바이트를 실시간 계량한다.

- **후반부 (`p = 50% → 100%` — 후면 리드스크루 Z-리프트 상승)**:
  1. 완전히 열린 7엽 조리개 안쪽 깊은 샤프트(`z = -48`)에서 **새 버전 황동 카트리지(`v1.x.x` 음각, 36T 기어 + 18T 에스케이프먼트 일체형)**가 중앙 수직 리드스크루 회전에 연동해 **`scale == 1.0` 실물 크기 그대로 전면(`z = +24`)까지 수직 상승(Z-Lift)**한다.
  2. 상승하면서 Metal 방향성 조명(`isUnlit = false`, 강체 법선)이 어두운 샤프트 음영(`depthBrightness: 0.42 → 1.0`)을 벗어나며 황동 림과 버전 각인에 선명한 스페큘러 하이라이트가 살아난다.
  3. 전송률 숫자 플랩(`his.flap.update.*`)은 `v1.0` 고속 전송 프로파일(`0.085s`, 단방향 탄도 낙하 + `1.5°` 반동)로 갱신된다.

### Phase 2-Pause — 오프라인 비상 제동 (`offline`)
1. 네트워크가 끊기면 구동 기어열과 카트리지 리프트가 즉시 클러치 이격된다.
2. 소켓 외곽의 **비상 브레이크 래칫 폴(`his.update.brake`)**이 `14°` 탄도 스윙으로 36T 기어 톱니에 물리적으로 물려 들어가며 짧은 `1.5°` 역반동과 함께 정지한다.
3. 주황색 커서(`HistorySheet.cursor`) 경고 인디케이터가 점등되고, 재연결 시 브레이크 폴이 먼저 `14°` 들어 올려져 해제된 뒤(`0.10s`) 정확히 멈췄던 톱니 위상에서 무슬립 재가속한다.

### Phase 3 — 풀 메커니컬 4단계 검인 (`verifying`: `SHA-256 → DMG → Cydeck.app → Gatekeeper`)
4개 검증 항목 각각이 통과되는 순간, 대응하는 사분면 관절 암(`index 0..3`)과 하단 기계식 키캡이 인과 연쇄로 체결된다:

| 순서 | 검증 항목 (`UpdateInstaller.Check`) | 기계적 체결 동작 (GPU 물리) |
|---|---|---|
| 1 | `SHA-256` (다이제스트) | 좌상 암(`link.0`) 폴 조가 카트리지 10시 노치로 탄도 전진 → **`2.0°` 스토퍼 반동 체결** + 하단 `SHA-256` 황동 키캡 물리 눌림(`Δy +2pt`) 잠금 |
| 2 | `DMG` (코드 서명) | 우상 암(`link.1`) 폴 조가 2시 노치 체결 + `DMG` 키캡 잠금 + 18T 에스케이프먼트 `1/4` 회전 클릭 |
| 3 | `Cydeck.app` (번들 검증) | 좌하 암(`link.2`) 폴 조가 8시 노치 체결 + `Cydeck.app` 키캡 잠금 |
| 4 | `Gatekeeper` (공증 확인) | 우하 암(`link.3`) 폴 조가 4시 노치 최종 체결 + `Gatekeeper` 키캡 잠금 + 4-폴 동시 클램프 진동(`1.5°` 미세 반동) |

- **검증 실패 / 릴리스 소멸 시**: 체결된 폴만 역순 해제 → 카트리지 후면 하강 → 7엽 조리개 폐쇄 → 사분면 칩 복귀 후 인라인 복구 상태로 복귀.

### Phase 4 — 설치 대기 프라임 (`ready`)
1. 4개 폴 조가 카트리지를 정확히 물고 고정한 상태에서 중앙 36T 구동기어와 18T 에스케이프먼트가 저속 정속 회전(`0.34s/tooth`)을 유지한다.
2. 오직 `UpdateNotice.canInstall == true` 시점에만 중앙 카트리지 히트 타겟(`update.install`)이 활성화된다.
3. **포인터 호버 피드백 (GPU 전용, 히트 타겟 고정)**: 마우스를 카트리지 위에 올리면 카트리지 프레스 링이 `Z +4pt` 미세 부상하며 외곽 황동 베벨에 하이라이트가 집중되고 4개 폴이 압착 준비 각도(`+3°`)로 긴장한다.

### Phase 5 — 실장 · 봉인 · 프로세스 핸드오프 (`installing / restarting` → `inherit`)
1. **카트리지 실장 (`installing`, `.lock`)**:
   - 사용자가 설치를 트리거하면 4개 폴이 일제히 안쪽으로 압착(`-0.16r`)되며 카트리지를 소켓 중심부로 깊게 밀어 넣는다(`CLUNK`, `z = +24 → -14`, `2.2°` 착좌 반동).
   - 7엽 황동 조리개 셔터가 역회전하며 카트리지 위를 완전히 봉인한다.
2. **베이 철수 & 새 프로세스 인계 (`restarting` → `inherit`)**:
   - 4개 관절 암이 팔꿈치 → 어깨 순으로 접혀 소켓 외곽 슬롯으로 수납된다.
   - 9열 바이트 레지스터가 후면 슬롯(`z = -44`)으로 복귀 수납되고, 외곽 파킹 도크의 9종 칩 다이와 16핀이 사분면 레일을 타고 중앙 소켓 위로 `1:1` 복귀 폐쇄된다.
   - `MotionJournal` / `UpdateStorage`의 공유 GPU 클록을 통해 재실행된 새 프로세스(메인 또는 HUD)가 **투명 프레임으로 정확히 이어받아** 마지막 외피 폐쇄와 라이브 `HistoryDrive` 위상을 무이음으로 마무리한다.

---

## 4. 폼팩터 적응 규칙 (Main `320/380pt` vs Compact HUD)

| 요소 | Main Panel (`320pt` / `380pt`) | Compact HUD (`~230×236`) |
|---|---|---|
| **사분면 칩 파킹 도크** | 상·하·좌·우 레일 풀 스트로크 전개 (`scale == 1.0`, 여유 공간 확보) | 보드 외곽 가장자리 레일 콤팩트 스트로크(`scale == 1.0`, 9종 칩이 조리개 링 둘레에 밀착 파킹; 잘림·축소 없음) |
| **9열 바이트 레지스터** | `hasRegister == true` (`height ≥ 640`) 시 상단 베이에서 1:1 전면 인출 | 생략 (하단 단일 라인 플랩 상태 + 진행 트랙만 표시) |
| **4-암 검인 기구** | 풀 2단 관절 암(`axle` + `wrist`) + 4개 폴 조 + 하단 4개 기계식 키캡 | 콤팩트 암 리치(`min(reach, width/2 - 14)`) + 4개 폴 조(하단 키캡 생략, 상태 캡션에 현재 검증명 표시) |
| **투명 외곽 (`alpha == 0`)** | 전 단계 외곽 2px 완전 투명 유지 | 전 단계 외곽 2px 완전 투명 유지 |

---

## 5. 공학적 불변식 및 검증 기준 (Implementation & Verification Gate)

1. **Zero-Scale / Zero-Fade / Zero-Layout**:
   - 전 Update 단계에서 모든 강체(`his.update.*`, `his.chip.*`, `his.pin.*`, `his.cam.*`, `his.figure.*`)는 `scale == .one` 유지(`corePose.scale == .one`, `linkageMount.scale == .one`).
   - `0` 레이아웃 패스, `0` 메인 스레드 애니메이션 타이머, 숨김/종료 시 `0 B` GPU 리소스 반환.
2. **접근성 완전 준수**:
   - `Reduce Motion`: 모든 레일 슬라이드·조리개·Z-리프트·반동·브레이크 폴 전이 `duration == 0` 즉시 정착.
   - `Increase Contrast`: 금속 `emissive = 0.56`, 그림자 알파 상한 `0.24`, 버전 각인·상태 텍스트 고대비 유지.
   - **EN/KO 무클리핑**: `320pt` 및 `380pt` 전 단계에서 텍스트·키캡 겹침 `0`.
3. **기존 테스트 및 신규 검증 스위트**:
   - 기존 `HistoryExchangeTests` 핵심 불변식(실측 진행률 구속, 10진 바이트 합산·캐리, 위상 보존, `update.install` 포커스·호버, 투명 외곽) 100% 유지.
   - 신규 `HistoryUpdateVisualLanguageTests`:
     - 전 단계 `scale == .one` 및 무페이드(`opacity`) 검증
     - 7엽 조리개 개방 → 카트리지 Z-리프트(`z: -48 → +24`) 인과 순서 검증
     - `offline` 비상 브레이크 폴 `14°` 체결 및 재개 위상 무슬립 검증
     - 4단계 검증 폴 순차 탄도 체결(`SHA-256 → DMG → Cydeck.app → Gatekeeper`) 검증
     - 메인(`320pt`) + HUD 풀 시퀀스 Metal 영상 및 6-프레임 스토리보드 렌더링 → RemoteDebug 검토함 업로드.
