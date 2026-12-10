# BBBase Godot SDK 변경 기록

## 1.17.2 — 2026-12-10

로그아웃과 겹친 refresh 뒤처리(BBSO-813). 공개 API 는 바뀌지 않는다.

- refresh 응답을 기다리는 사이 `auth.logout()` 해서 응답을 버릴 때, 그 응답의 리프레시 토큰으로 `POST /auth/logout` 을 한 번 보낸다
  (회전이 먼저 끝나면 로그아웃 요청의 옛 토큰으로는 서버 세션이 끝나지 않는다). 기다리지 않고 재시도하지 않으며, 실패해도
  세션과 `session_expired`·`banned`·`request_failed` 를 건드리지 않는다. 이때 `auth.refresh()` 가 돌려주는 토큰은 폐기 대상이다.
- `banned` 핸들러의 런타임 오류는 `session_expired` 처럼 `emit` 쪽으로 전파되지 않아 코드를 바꾸지 않고 동작 테스트로 고정한다.

## 1.17.1 — 2026-12-09

401 재시도 경로 정리(BBSO-757). 공개 API 는 바뀌지 않는다.

- 401 뒤 재전송 직전에 지금 세션의 user_id 를 요청을 보낼 때의 user_id 와 비교해, **다른 계정으로 바뀌었으면 재전송하지 않고** 받은 401 을
  결과로 돌려준다(새 계정 세션은 건드리지 않고 `session_expired` 도 없다). 다른 요청이 이미 회전한 경우·refresh 성공 뒤 모두.
  refresh 를 기다리는 사이 로그아웃했으면 역시 재전송하지 않는다.
- `auth.refresh()` — 응답을 기다리는 사이 다른 경로(로그아웃·재로그인)가 세션을 바꿨으면 그 세션을 옛 계정의 토큰으로 덮어쓰지 않는다.
  응답은 저장하지 않고 그대로 돌려주므로, 이때 돌려받은 결과(userId·토큰)는 지금 세션이 아니다.
- 자동 refresh 가 401 을 받았는데 그 사이 로그아웃해 세션이 비어 있으면, 세션 정리·`session_expired` 없이 실패만 돌려준다(원 호출은 그 401 로 끝난다).
  로그아웃 요청이 회전보다 먼저 리프레시 토큰을 폐기한 경우다. 처음부터 리프레시 토큰이 없던 경우의 동작은 그대로다.
- `session_expired` 핸들러의 런타임 오류는 GDScript 에 예외가 없어 `emit` 쪽으로 전파되지 않는 것으로 본다 — 다음 핸들러도 불리고 SDK 는 원래
  결과를 돌려준다. 코드는 바꾸지 않았고 동작 테스트(`godot_refresh_test.gd`)로 고정한다.

## 1.17.0 — 2026-12-08

리프레시 토큰과 게스트 비밀값을 암호화 파일로 옮긴다(BBSO-493). 공개 API 는 바뀌지 않는다. 설계·한계: `docs/BBBASE_SDK_SECRET_STORAGE.md`.

> ⚠ **올린 뒤 1.16.x 이하로 되돌리지 말 것.** 옛 SDK 는 암호화 파일을 읽지 못하고 평문은 이미 지워져, ENFORCE 프로젝트에서 게스트가 잠긴다.

- Godot 만으로는 OS 보안 저장소(Keychain·Keystore)를 쓸 수 없어(GDExtension·네이티브 플러그인 필요) `user://bbbase_secrets.cfg` 를
  `ConfigFile.save_encrypted_pass` 로 쓴다. 키는 `sha256(OS.get_unique_id() + ":bbbase.secret.v1")` — 파일만 복사해 다른 기기에서 열 수 없다.
  기본 device_id(`get_unique_id()`)이고 1.17.0 이 쓴 세션 파일이면 백업만으로도 열 수 없다(아래 device_id 표식). 게임이 `get_unique_id()` 값을
  따로 저장해 두면 백업만으로 열 수 있다.
  같은 기기의 루팅·탈옥이나 키 유도 방식을 아는 공격은 막지 못한다. `get_unique_id()` 가 빈 플랫폼(Web 등)은 지금처럼 평문.
- 새 클래스 `BBBaseSecretVault`(`runtime/secret_vault.gd`). 파일은 `.tmp` 에 쓰고 → 다시 읽어 확인하고 → 원본 자리로 rename 한다.
  원본이 없거나 깨졌는데 `.tmp` 가 정상으로 열리면 `.tmp` 를 읽는다.
- **마이그레이션**: 1.16.0 이하가 평문으로 남긴 리프레시 토큰(`bbbase_session.cfg`, 세션을 만들 때)과 게스트 비밀값(`bbbase_guest.cfg`,
  처음 읽을 때, 그 프로젝트·기기 ID 의 항목만)을 옮긴다. 암호화 파일에 쓴 값을 다시 읽어 확인한 **뒤에만** 평문을 지우므로 어느 단계에서
  프로세스가 kill 돼도 값을 잃지 않는다. 멱등. 다른 프로젝트·기기 ID 의 평문 값은 건드리지 않는다.
- **읽기**: 암호화 파일 → 평문. 암호화 파일을 열지 못하면(다른 기기 키·손상) 덮어쓰지도 지우지도 않고 평문으로 폴백한다.
- `clear()` 는 리프레시 토큰을 양쪽에서 지운다. 게스트 비밀값은 지금처럼 남기고, `remove_guest_secret` 은 양쪽에서 지운다.
- 평문 파일(`bbbase_session.cfg`·`bbbase_guest.cfg`)도 `.tmp` 에 쓰고 rename 한다 — 쓰는 도중 멈춰도 다른 기기 ID 의 값이 깨지지 않는다.
- 세션(user_id)이 없으면 암호화 파일의 리프레시 토큰을 읽지 않는다.
- 세션 파일에 기본 device_id(= `OS.get_unique_id()`, 암호화 키 재료) 원값을 쓰지 않는다 — `device_id_source = "os"` 표식만 쓰고 읽을 때
  되살린다(`session.device_id` 값은 그대로). 1.16.0 이하 세션 파일의 원값은 처음 실행될 때 표식 형태로 다시 쓴다. 사용자 지정 device_id 는 원값.
- `clear()` 는 세션 `.tmp` 도 원본보다 먼저 지운다(남은 `.tmp` 로 로그아웃한 세션이 되살아나지 않게).
- 암호화 파일 쓰기가 실패해 평문에 쓸 때는 "평문이 더 최신" 표시(`refresh_token_plain_newer`, `[guest_plain_newer]`)를 같은 저장에 남긴다 —
  옛 암호화 값을 지우지 못해도 평문의 새 값이 이기고, 회복되면 새 값을 옮긴 뒤 평문과 표시를 함께 지운다.
- 배포 전 후속(BBSO-769):
  - 표시가 남은 상태에서 일반 쓰기(`update_tokens`·`save_guest_secret`)를 하면 평문 값부터 새 값으로 바꿔 저장한 뒤 암호화 파일에 쓴다 —
    암호화 파일에 쓴 뒤 평문·표시를 지우기 전에 멈춰도 옛 평문이 이기지 않는다.
  - 세션을 복원할 때 `OS.get_unique_id()` 가 빈 값이면, 그 실행에서 세션을 다시 써도 `device_id_source = "os"` 표식을 남긴다
    (메모리의 `device_id` 는 지금처럼 ""). 기기 ID 를 다시 읽을 수 있는 실행에서 되살아난다.
  - 평문 파일의 마지막 섹션에 끝 표지(`[bbbase_end] complete=true`)를 쓴다. 끝 표지가 있는 `.tmp` 는 rename 직전에 멈춘 완전한 파일로 보고
    원본보다 먼저 읽는다(다음 쓰기의 기준도 같은 읽기). 끝 표지가 없는 1.16 이하 파일은 그대로 읽힌다.
  - 열 수 없는 암호화 파일(다른 기기의 백업·`get_unique_id()` 변경)은 지우지 않고 `bbbase_secrets.cfg.unreadable`
    (이미 있으면 `.unreadable.1`, `.2` …)로 옮겨 보존한 뒤 새 파일을 시작한다 — 그 뒤로 평문으로만 저장하던 문제를 없앤다.
    옮긴 파일은 SDK 가 다시 읽지 않는다. 옮기는 것은 내용이 이 키로 열리지 않는 오류(`ERR_FILE_UNRECOGNIZED`·`ERR_FILE_CORRUPT`·
    `ERR_PARSE_ERROR`)뿐이고, 원본·`.tmp` 중 하나라도 그 밖의 열기 오류(일시적일 수 있음)면 아무 파일도 건드리지 않고 평문(+표시)으로 폴백한다.
    원본 없이 열 수 없는 `.tmp` 만 있을 때도 같은 규칙이다(덮어쓰지 않는다).

## 1.16.0 — 2026-12-08

계정 삭제·데이터 내보내기(BBSO-379). 서버의 `DELETE /auth/me`·`GET /auth/me/export`(2026-12-08 `develop`)가 필요하다.

- 삭제 때 지우는 비밀값의 기기 ID 는 **세션에 기록된 값이 우선**이고, 인자는 **게스트로 로그인한** 옛 세션(기기 ID 없음)에서만 쓴다.
  게스트가 아닌 세션·로그인 수단을 모르는 세션에서는 인자를 무시하고 비밀값을 지우지 않는다.
  옛 형식 세션(기기 ID 칸 없음)은 그대로 읽혀 로그인 상태가 유지된다.
- `BBBase.auth.delete_account(device_id := "")` — 계정 즉시 삭제(되돌릴 수 없음). 성공하면 로컬 세션과 이 기기의
  게스트 비밀값(`user://bbbase_guest.cfg` 의 그 항목만)을 지운다. 기기 ID 는 유지 → 다시 로그인하면 새 계정.
  성공 때는 `session_expired` 를 방출하지 않는다. 확인 UI 는 게임의 몫이고, 게스트 보호 모드가 OFF·GRACE 면
  deviceId 를 아는 쪽이 삭제까지 할 수 있으니 ENFORCE 를 권장한다.
- `BBBase.auth.export_data()` — 내 데이터 JSON 을 그대로 `res.data` 로. 429 `RATE_LIMIT_EXCEEDED` 는 재시도하지 않고
  `BBBaseResult.retry_after_sec()`(새 함수 — `error_details.retryAfterSec`, 없으면 `Retry-After` 헤더, 모르면 -1)로 남은 초를 준다.
- 401 `GAME_USER_DELETED`(모든 인증 호출) — refresh 하지 않고 세션을 정리한 뒤 `session_expired` 를 방출한다.
  `BBBaseErrorCodes.GAME_USER_DELETED` 추가.
- `BBBaseSession.device_id` — 게스트 로그인에 쓴 기기 ID 를 세션(`user://bbbase_session.cfg`)에 남긴다.
  `set_session` 에 선택 인자 `p_device_id` 추가, `remove_guest_secret(project_id, device_id)` 추가.
- 삭제 응답을 기다리는 사이 같은 계정의 다른 요청이 401 `GAME_USER_DELETED` 를 먼저 받아도, 삭제가 성공하면
  `session_expired` 를 방출하지 않고 이 기기의 비밀값도 지운다(요청 전에 잡아 둔 userId·기기 ID·로그인 수단으로 판단).
  그 사이의 정리는 이벤트 없이 하고, 삭제가 실패로 끝났을 때만 그때 한 번 방출한다(BBSO-752).
- 같은 계정의 삭제가 여럿 겹치면(탈퇴 버튼 두 번 등) 보류한 `session_expired` 는 마지막 요청이 끝날 때만 판정한다 — 한 번이라도 성공했으면 0회, 모두 실패했고 그 사이 조용히 정리했으면 1회(BBSO-752).
- 401 `GAME_USER_DELETED` 정리는 요청 시점의 **userId** 로 판단한다 — 같은 계정의 refresh 로 토큰만 바뀐 경우에도 정리하고,
  다른 계정으로 로그인했으면 건드리지 않는다(BBSO-752).
- 문서: 삭제의 `device_id` 인자는 그 세션이 게스트 로그인에 쓴 값만 넘길 것(다른 값은 그 기기의 다른 게스트 계정을 ENFORCE 에서 잠글 수 있다).
- 401 `GUEST_SECRET_REQUIRED`·`GUEST_SECRET_INVALID`(강제 모드의 `link_guest` 등)는 토큰 만료가 아니므로
  자동 refresh 하지 않는다 — 세션을 그대로 두고 `session_expired` 없이 그 결과를 그대로 돌려준다. 예전에는
  refresh 를 한 번 해 토큰만 불필요하게 회전하고 재시도도 같은 401 로 끝났다(BBSO-761).

## 1.15.1

이 파일은 1.16.0 부터 쓴다 — 그 전 기록은 git log(`sdk/godot`).
