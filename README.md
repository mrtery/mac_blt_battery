# BTBattery — 블루투스 배터리 메뉴바 앱

연결된 블루투스 장치(키보드·마우스·AirPods 등)의 배터리를 메뉴바에서 한 번에 보여줍니다.

- 메뉴바: 가장 낮은 배터리 % 표시
- 팝업: 장치별 아이콘·이름·배터리 바 (AirPods는 왼쪽/오른쪽/케이스 각각), 20% 이하 빨강, 50% 이하 주황
- 배터리 부족 알림: 기준(10/20/30%, 기본 20%, 팝업에서 선택·저장) 이하로 떨어지면 macOS 알림 1회 (회복 후 다시 떨어지면 재알림). 첫 실행 시 알림 허용 필요
- 로그인 시 자동 실행: 팝업의 스위치로 켜고 끔 (기본 꺼짐). 시스템 설정 → 일반 → 로그인 항목에도 표시됨
- 60초마다 자동 갱신, 새로고침 버튼, ⌘Q 종료
- 데이터 출처: `system_profiler SPBluetoothDataType -json` (권한 요청 없음)
- Logitech 마우스 등 macOS가 배터리를 모르는 장치는 HID++(Logitech 자체 프로토콜)로 직접 조회해서 채움
  - 블루투스 주소로 장치를 짝지음 (이름을 바꿔도, 같은 모델이 여러 대여도 정확)
  - 응답 대기 0.5초. 기본 목록을 먼저 보여주고 HID++ 값은 뒤이어 채움 (macOS 값이 있으면 그 값을 우선)
  - 블루투스 직결 장치만 지원 (Unifying/Bolt 수신기 연결은 미지원)
- 충전 중 표시: 장치 이름 옆 초록 "⚡ 충전 중" 배지 + 초록 배터리 바 (Logitech HID++ 장치만, macOS는 충전 상태를 알려주지 않음). 충전 중에는 배터리 부족 알림 생략
  - 충전 상태는 5초마다 HID++로 다시 읽음 (장치가 케이블 연결·분리를 스스로 알려주지 않음). 전체 목록은 60초마다 갱신

## 빌드 & 실행

```bash
./scripts/make-signing-cert.sh   # 최초 1회: 로컬 서명 인증서 생성 (키체인에 저장)
./build-app.sh && open build/BTBattery.app
```

로컬 인증서로 서명하면 다시 빌드해도 서명이 같아서 입력 모니터링·알림 권한이 유지됩니다. 인증서가 없으면 ad-hoc 서명으로 빌드되고, 빌드할 때마다 권한을 다시 허용해야 합니다.

빌드할 때 키체인이 서명 키 사용을 물으면 **"허용"**을 누르세요("항상 허용"은 누르지 마세요). 서명 키를 묻지 않고 쓰게 두면, 같은 계정에서 도는 다른 프로그램이 자기를 이 인증서로 서명해 앱의 입력 모니터링 권한을 넘겨받을 수 있습니다. 앱은 Hardened Runtime으로 서명되어 다른 코드를 끼워 넣을 수 없습니다.

Logitech 장치의 배터리·충전 상태를 읽으려면 **입력 모니터링** 권한이 필요합니다 (팝업의 "권한 요청" 버튼).

로그인 시 자동 실행은 앱 위치 기준으로 등록됩니다. 앱을 `/Applications`로 옮겨 쓰려면 옮긴 뒤 스위치를 다시 켜 주세요.

## 구조

| 파일 | 역할 |
|---|---|
| `BluetoothDevice.swift` | 모델 + system_profiler JSON 파서 |
| `BatteryStore.swift` | 주기적 조회, 상태 보관 |
| `BTBatteryApp.swift` | MenuBarExtra, 메뉴바 라벨, 색/아이콘 규칙 |
| `DeviceListView.swift` | 팝업 UI |
| `HIDPPBattery.swift` | Logitech HID++ 메시지 구성/해석, 장치 조회 |
| `LaunchAtLogin.swift` | 로그인 시 자동 실행 (SMAppService) |
| `LowBatteryAlerts.swift` | 배터리 부족 알림 판단, macOS 알림 전송 |
| `Resources/AppIcon.icns` | 앱 아이콘 (`scripts/make-icon.swift`로 생성) |

## 로그

```bash
/usr/bin/log show --last 5m --predicate 'subsystem == "local.btbattery"'   # 오류·경고
/usr/bin/log stream --level debug --predicate 'subsystem == "local.btbattery"'   # 매 조회 결과 (실시간)
```

로그에서 장치 이름은 해시로 가려집니다 (이름에 실명이 들어갈 수 있어서).

## 테스트

`swift test` (Swift Testing, Xcode 필요). Command Line Tools만 설치된 환경에서는 `Testing` 모듈이 불완전해 실행되지 않습니다.

## 한계

- macOS도 HID++도 배터리를 주지 않는 장치는 "배터리 정보 없음"으로 표시됩니다.
- **키 입력을 바꾸는 앱(Karabiner-Elements 등)을 쓰면 그 키보드는 충전 표시가 안 될 수 있습니다.** 이런 앱은 키보드를 독점해서 열기 때문에 이 앱이 HID++로 읽을 수 없습니다(로그에 `cannot open … (-536870203)`, 즉 `kIOReturnExclusiveAccess`). 배터리 %는 macOS 값으로 계속 보입니다. 충전 표시가 필요하면 Karabiner-Elements 설정의 Devices 탭에서 그 키보드의 "Modify events"를 끄세요(그 키보드에서는 키 변경이 적용되지 않습니다).
