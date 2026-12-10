# BBBase Godot SDK

BBBase BaaS 공식 Godot SDK (Godot 4.1+, **GDScript**). 게스트/소셜 로그인, 레코드 저장·조회
(compareMode 병합), 리더보드 조회를 **`await`** 로 제공한다. REST 직접 호출 대신 설치 후
설정값만 입력하면 된다. 외부 의존성 0 (Godot 내장 `HTTPRequest`/`JSON`/`ConfigFile` 만 사용).

## 설치

1. `addons/bbbase/` 폴더를 게임 프로젝트의 `res://addons/` 아래로 복사
   (또는 Godot **AssetLib** 에서 "BBBase" 검색 → 설치).
2. **Project ▸ Project Settings ▸ Plugins** 에서 **BBBase** 를 **Enable**.
   → `BBBase` autoload 싱글톤이 자동 등록된다.
3. 메뉴 **Project ▸ Tools ▸ "BBBase: 설정 열기/생성"** 클릭 → `res://bbbase_settings.tres`
   가 생성되고 Inspector 에 열린다. `base_url` / `project_id` / `api_key` 입력
   (대시보드 https://bbbase.io 에서 발급).

> API 키는 클라이언트 임베드(공개 취급)지만 `.gitignore` 에 `bbbase_settings.tres` 추가 권장.

## 사용

```gdscript
func _ready() -> void:
    BBBase.init()                                   # res://bbbase_settings.tres 로드

    var login := await BBBase.auth.login_guest()    # 게스트 (기기 식별자 자동)
    # await BBBase.auth.login_google(id_token)      # 구글 (게임이 받은 idToken)
    # await BBBase.auth.login_apps_in_toss(code)    # 앱인토스
    if not login.ok:
        push_error("%s: %s" % [login.error_code, login.error_message]); return

    await BBBase.records.save_mine({ "best_time": 4.35, "stars": 120 })
    var me := await BBBase.records.load_mine()       # me.data = 레코드(없으면 null)
    var top := await BBBase.leaderboards.get_top_entries("LB_ID", 10)
    for row in top.data:
        print("#%s %s %s" % [row.get("rank"), row.get("entityId"), row.get("score")])

    # 리그(티어 승격/강등): league_points 저장이 곧 점수 반영
    await BBBase.records.save_mine({ "league_points": 250 })
    var st := await BBBase.leagues.get_my_status_mine("LEAGUE_ID")   # st.data.tier / rank / score
    # 비참가자를 순위에서 빼는 리그(KEEP): 이번 주기 미참가면 st.data.rank == null
    # 결과 팝업은 st.data.lastResult.period == st.data.currentPeriod 일 때만
```

전체 예제는 `addons/bbbase/samples/quickstart.gd` 참고.

### 게스트 비밀값

서버가 첫 게스트 로그인 때 주는 비밀값을 SDK 가 저장해 두고(로그아웃해도 남는다,
`persist_session` 과 무관) 다음 로그인부터 보낸다. 게임이 할 일은 오류 안내뿐이다 —
`GUEST_SECRET_REQUIRED`·`GUEST_SECRET_INVALID`(401)면 새 `device_id` 로 새 게스트를 만들거나 연동한 계정으로
로그인하게 한다. `user://` 가 영속되지 않는 환경에서는 발급받지 않는다.

**저장 위치(1.17.0+).** Godot 만으로는 OS 보안 저장소(Keychain·Keystore)를 쓸 수 없어서, 리프레시 토큰과 게스트 비밀값을
암호화 파일에 둔다. 1.16.0 이하가 평문으로 남긴 값은 세션을 만들 때(리프레시 토큰)와 비밀값을 처음 읽을 때 옮기고,
암호화 파일에 쓴 값을 다시 읽어 확인한 뒤에만 평문을 지운다. 자세한 내용·한계: `docs/BBBASE_SDK_SECRET_STORAGE.md`.

| 값 | `OS.get_unique_id()` 가 있는 플랫폼 | 없는 플랫폼(Web 등) |
|---|---|---|
| 리프레시 토큰·게스트 비밀값 | `user://bbbase_secrets.cfg` (`ConfigFile.save_encrypted_pass`, 키 = sha256(`get_unique_id()` + ":bbbase.secret.v1")) | 평문(`bbbase_session.cfg`·`bbbase_guest.cfg`) |
| user_id·access_token·provider·device_id | `user://bbbase_session.cfg`(평문. 기본 device_id 는 원값 대신 표식만) | 같음 |

암호화 파일은 다른 기기로 복사하면 열리지 않는다 — 기본 device_id(`get_unique_id()`)이고 1.17.0 이 쓴 세션 파일이면 백업만으로는 열 수 없다
(세션 파일에 키 재료인 `get_unique_id()` 원값을 남기지 않는다). 게임이 `get_unique_id()` 값을 따로 `user://` 에 저장하면(그 값에서 만든
사용자 지정 deviceId 포함) 백업만으로 열 수 있다. 같은 기기에서 앱 권한을 가진 쪽(루팅·탈옥 포함)은 키를 다시 만들 수 있다.
`get_unique_id()` 가 바뀌면(OS 재설치 등) 파일을 열지 못해 비밀값을 잃은 것과 같다.

> ⚠ **1.17.0 으로 올린 뒤 1.16.x 이하로 되돌리지 마세요.** 옛 SDK 는 암호화 파일을 읽지 못하고 평문은 이미 지워져, 게스트 비밀값 강제(ENFORCE)
> 프로젝트에서는 그 게스트 계정에 다시 들어갈 수 없습니다(운영자 초기화로만 복구).

### 계정 삭제·데이터 내보내기 (1.16.0+)

```gdscript
# 확인 UI 는 게임의 몫 — SDK 는 묻지 않고 바로 지운다(되돌릴 수 없음)
var del := await BBBase.auth.delete_account()   # data = {deletionId, deletedAt, forfeitedMatches, abortedMatches, leftWaitingRooms}
var ex := await BBBase.auth.export_data()       # data = 서버 JSON 그대로(Dictionary)
if not ex.ok and ex.error_code == BBBaseErrorCodes.RATE_LIMIT_EXCEEDED:
    show_toast("%d초 뒤에 다시 시도하세요" % ex.retry_after_sec())   # 자동 재시도 없음
```

- `delete_account()` 는 **즉시 지우고 되돌릴 수 없다.** 확인 UI 는 게임의 몫이다. 진행 중 매치는 서버가 기권 처리한다.
- 게스트 비밀값 모드가 OFF·GRACE 면 deviceId 를 아는 쪽이 그 계정으로 로그인해 **삭제까지** 할 수 있다 —
  삭제를 제공하는 게임은 `guestSecretMode` **ENFORCE** 를 권장한다.
- 성공하면 로컬 세션과 이 기기의 게스트 비밀값을 지우고(기기 ID 는 그대로 — 다시 로그인하면 새 계정), `session_expired` 는 방출하지 않는다.
  **게스트로 로그인한** 1.15.x 이하 세션은 게스트 기기 ID 를 모르므로 `delete_account(device_id)` 로 넘긴다(세션에 값이 있거나 게스트가 아닌 세션이면 인자는 무시).
- ⚠️ **`delete_account(device_id)` 의 인자는 그 세션이 게스트 로그인에 쓴 값만 넘긴다.** 다른 값을 넘기면 그 기기의 다른 게스트 계정 비밀값이
  지워져 ENFORCE 에서 그 계정이 잠길 수 있다(SDK 는 비밀값이 어느 계정 것인지 확인할 수 없다).
- 삭제를 기다리는 사이 같은 계정의 다른 요청이 401 `GAME_USER_DELETED` 를 받아도 세션만 조용히 지운다. 삭제가 성공하면
  `session_expired` 는 끝까지 방출하지 않고, 실패로 끝나면 그때 한 번 방출한다.
- 제재 중이면 403 `USER_BANNED`. 이미 삭제된 계정(어느 호출이든 401 `GAME_USER_DELETED`)은 refresh 없이 세션을 정리하고 `session_expired` 를 방출한다.
- `export_data()` 는 유저당 60초에 한 번 — 넘으면 429 `RATE_LIMIT_EXCEEDED`, `retry_after_sec()` 가 남은 초다.

### 턴제 매치·대기열 매칭 (1.15.0+)

```gdscript
var room := await BBBase.matches.create_room("tictactoe")        # 또는 join_room(code) / matchmaking.find_match(def)
var sub := BBBase.matches.subscribe(room.data.id)                 # 시그널 updated / finished / failed / ended
sub.updated.connect(func(u: Dictionary) -> void: draw(u.view, u.myTurn))
var mv := await BBBase.matches.move(room.data.id, "place", {"cell": 4}, last_seq)   # 재전송 안전(client_move_id 자동)
var left := BBBase.clock.remaining_ms(sub.last.get("deadlineAt"))  # 서버 시각 기준 카운트다운(-1 = 없음)
```

- `matches`: `create_room` · `join_room` · `mine` · `get_match` · `wait_events`(long-poll) · `move` · `leave` · `subscribe`
- `matchmaking`: `enqueue` · `cancel` · `status` · `wait_match` · `find_match`, 시그널 `status_changed`
- 취소: `BBBaseCancelToken` → `token.cancel()`(진행 중 long-poll 이 바로 끝남, `ABORTED`)
- 예제 씬: `addons/bbbase/samples/tic_tac_toe.tscn` (틱택토 1:1 — 방 코드·빠른 매칭)

## 반환 규약 — `BBBaseResult`

GDScript 엔 예외가 없어, **모든 호출은 `BBBaseResult` 를 반환**한다.

| 필드 | 의미 |
|---|---|
| `ok: bool` | 성공 여부 |
| `data` | 성공 시 응답(Dictionary/Array). 없거나 204 면 `null` |
| `error_code: String` | 실패 시 에러코드 (`BBBaseErrorCodes` 상수로 분기) |
| `error_message: String` | 사람용 메시지 |
| `status: int` | HTTP 상태. 네트워크 등 합성 에러는 0 |
| `is_network_error: bool` | 연결/타임아웃 실패 여부 |

> `load_*` / `delete_*` 에서 레코드가 없으면 **에러가 아니라** `ok=true, data=null` 로 온다.

## 핵심 규칙

- **저장은 덮어쓰기가 아님** — 컬럼별 compareMode(`NONE`/`MIN`/`MAX`/`INCREMENT`)로 서버가 병합.
  클라이언트는 비교 없이 그냥 저장하면 더 좋은 기록일 때만 갱신된다.
- **에러는 `result.error_code` 로 분기** (`BBBaseErrorCodes` 상수). 메시지는 사람용.
- **userId 는 BBBase 가 발급** — 직접 만들지 말 것. 본인 레코드는 `entity_type="user"` + 내 `user_id()`.
- 컬럼/리더보드/유니크 제약/프로바이더 client ID 는 **운영자가 대시보드·CLI 로 사전 정의**.

## 더 알아보기

- 연동 규약(전체): https://api.bbbase.io/llms.txt
- 정확한 엔드포인트·필드: https://api.bbbase.io/docs-json
