extends RefCounted
class_name BBBaseErrorCodes
## 자주 만나는 BBBase 에러코드 상수. 문자열 하드코딩 대신 이 상수로 분기하라.
## 전체 목록은 https://api.bbbase.io/llms.txt 참고. 서버가 새 코드를 추가할 수 있으니
## 여기 없는 code 도 그대로 BBBaseResult.error_code 로 들어온다.

# ── 클라이언트 합성(서버 응답 아님) ──
const NETWORK_ERROR := "NETWORK_ERROR"
const NOT_INITIALIZED := "NOT_INITIALIZED"
const NOT_LOGGED_IN := "NOT_LOGGED_IN"
## 호출자가 BBBaseCancelToken 으로 요청·대기를 취소했다.
const ABORTED := "ABORTED"
## matchmaking.wait_match/find_match 가 기다리던 티켓이 만료됐다(서버 NONE + reason EXPIRED).
## 다시 넣을지 유저에게 물을 것.
const MATCHMAKING_EXPIRED := "MATCHMAKING_EXPIRED"

# ── 서버 ──
const UNKNOWN_COLUMN := "UNKNOWN_COLUMN"
## user 외 entityType 인데 그 scope 의 스키마가 하나도 없음 — 운영자가 먼저 스키마를 정의해야 한다.
const UNKNOWN_ENTITY_TYPE := "UNKNOWN_ENTITY_TYPE"
const DUPLICATE_VALUE := "DUPLICATE_VALUE"
const OPERATION_ID_CONFLICT := "OPERATION_ID_CONFLICT"
const RECORD_NOT_FOUND := "RECORD_NOT_FOUND"
const ENTITY_RECORD_NOT_FOUND := "ENTITY_RECORD_NOT_FOUND"
const RATE_LIMIT_EXCEEDED := "RATE_LIMIT_EXCEEDED"
const TOO_MANY_REQUESTS := "TOO_MANY_REQUESTS"
const LEADERBOARD_SCORE_NOT_FOUND := "LEADERBOARD_SCORE_NOT_FOUND"
const UNAUTHORIZED := "UNAUTHORIZED"
## API 키가 없거나 틀림(401) — 설정 문제라 재로그인으로 풀리지 않는다. SDK 는 세션을 지우지 않는다.
const INVALID_API_KEY := "INVALID_API_KEY"
## 이미 회전된 리프레시 토큰이 다시 쓰였다(401, 토큰 복제 의심). 서버가 그 세션 계열을 모두 끊었으므로
## SDK 가 세션을 정리하고 session_expired 를 방출한다 — 재로그인하면 된다.
const REFRESH_TOKEN_REUSED := "REFRESH_TOKEN_REUSED"
## 이 계정은 삭제됐다(401). SDK 는 refresh 하지 않고 세션을 정리한 뒤 session_expired 를 방출한다(1.16.0+) —
## 같은 기기 ID 로 다시 로그인하면 새 계정이다.
const GAME_USER_DELETED := "GAME_USER_DELETED"
const FORBIDDEN := "FORBIDDEN"
## 운영자가 제재한 계정. 재시도/재로그인해도 계속 실패한다 —
## error_details 의 expires_at(null=영구)·reason 으로 정지 안내를 띄울 것.
const USER_BANNED := "USER_BANNED"
const AUTH_PROVIDER_NOT_CONFIGURED := "AUTH_PROVIDER_NOT_CONFIGURED"
## 게스트 비밀값 강제 프로젝트에서 비밀값 없이 로그인(401). 이 기기가 값을 잃은 것이니
## 새 device_id 로 새 게스트를 만들거나 연동해 둔 계정으로 로그인하게 안내한다.
const GUEST_SECRET_REQUIRED := "GUEST_SECRET_REQUIRED"
## 저장해 둔 게스트 비밀값이 서버에 묶인 것과 다르다(401). 안내는 위와 같다.
const GUEST_SECRET_INVALID := "GUEST_SECRET_INVALID"
## 프로젝트가 이 로그인 수단을 막아 두었다(403).
const LOGIN_PROVIDER_NOT_ALLOWED := "LOGIN_PROVIDER_NOT_ALLOWED"
## 외부 발급자 토큰을 검증하지 못했다(401).
const INVALID_EXTERNAL_TOKEN := "INVALID_EXTERNAL_TOKEN"
## 비밀(서버) 키를 게임 클라에 넣었다(403) — 클라에는 공개 API 키를 쓴다.
const SECRET_KEY_NOT_ALLOWED := "SECRET_KEY_NOT_ALLOWED"
const INVALID_INPUT := "INVALID_INPUT"
const PLAN_LIMIT_EXCEEDED := "PLAN_LIMIT_EXCEEDED"

# ── 레코드 쓰기 정책·제약 ──
## 서버 전용(writePolicy=SERVER) 컬럼에 클라가 썼다(403). error_details.columns 에 컬럼 목록.
const SERVER_ONLY_COLUMN := "SERVER_ONLY_COLUMN"
## 접근 정책이 SERVER 인 entity_type 에 클라가 썼다(403).
const ENTITY_SERVER_ONLY := "ENTITY_SERVER_ONLY"
## 접근 정책이 OWNER 인 entity_type 의 남의(또는 주인 없는) 레코드를 고치려 했다(403).
const ENTITY_OWNER_ONLY := "ENTITY_OWNER_ONLY"
## NUMBER 컬럼 제약(min/max, INCREMENT 의 maxDelta) 밖의 값(400).
const VALUE_OUT_OF_RANGE := "VALUE_OUT_OF_RANGE"
const TYPE_MISMATCH := "TYPE_MISMATCH"

# ── 공유 카운터 ──
## 그런 이름의 카운터가 없음 — 운영자가 먼저 대시보드/CLI 로 등록해야 한다.
const COUNTER_NOT_FOUND := "COUNTER_NOT_FOUND"
## 이 유저가 이번 구간에 더할 수 있는 총량을 다 썼다(429). 재시도하지 말고 UI 로 안내할 것 —
## 다음 구간이 시작되기 전까지 계속 실패한다. error_details 에 perUserLimit / windowKey.
const COUNTER_LIMIT_EXCEEDED := "COUNTER_LIMIT_EXCEEDED"
## delta 가 카운터의 maxDelta 를 넘었다(0·음수도 불가 — 카운터는 올라가기만 한다).
const INVALID_COUNTER_DELTA := "INVALID_COUNTER_DELTA"

# ── 매치(턴제) ──
## 프로젝트의 매치 기능이 꺼져 있다(403) — 운영자에게 문의.
const MATCHES_DISABLED := "MATCHES_DISABLED"
const MATCH_NOT_FOUND := "MATCH_NOT_FOUND"
## 끝났거나(FINISHED/ABORTED) 아직 시작 전인 매치에 행동했다(409).
const MATCH_NOT_ACTIVE := "MATCH_NOT_ACTIVE"
const MATCH_FULL := "MATCH_FULL"
## 이 매치의 참가자가 아니다(403).
const NOT_IN_MATCH := "NOT_IN_MATCH"
const NOT_YOUR_TURN := "NOT_YOUR_TURN"
## 규칙이 거절한 행동(400). error_details.reason 에 규칙이 준 이유(예 "CELL_TAKEN").
const INVALID_MOVE := "INVALID_MOVE"
## 엄격 모드(seq 지정)에서 화면이 낡았다(409). error_details.seq 가 서버의 현재 seq — 다시 읽고 둘 것.
const MATCH_SEQ_MISMATCH := "MATCH_SEQ_MISMATCH"
## 동시 행동 경합이 3번 연속 졌다(409) — 같은 client_move_id 로 다시 보내면 된다(SDK 가 자동 재전송).
const MATCH_CONFLICT := "MATCH_CONFLICT"
const MATCH_RUNTIME_MISMATCH := "MATCH_RUNTIME_MISMATCH"
## 서버 전용 매치 정의 — 게임 클라가 방을 만들거나 대기열에 넣을 수 없다(403).
const MATCH_SERVER_ONLY := "MATCH_SERVER_ONLY"
## 유저당 대기방은 하나(409). error_details.matchId 가 기존 방.
const ALREADY_IN_WAITING_ROOM := "ALREADY_IN_WAITING_ROOM"
const MATCH_DEFINITION_NOT_FOUND := "MATCH_DEFINITION_NOT_FOUND"
const MATCH_DEFINITION_INACTIVE := "MATCH_DEFINITION_INACTIVE"
## 규칙 코드 실행 실패(5xx) — 다시 보내도 같다(SDK 는 재전송하지 않는다).
const RULE_EXECUTION_FAILED := "RULE_EXECUTION_FAILED"
const RULE_RUNNER_BUSY := "RULE_RUNNER_BUSY"

# ── 대기열 매칭 ──
## 이미 대기열에 있다(409, 프로젝트당 티켓 하나). error_details.definition·since.
const ALREADY_IN_QUEUE := "ALREADY_IN_QUEUE"
## 같은 정의의 진행 중 매치가 상한만큼 있다(409). error_details.matchId 로 이어 하기.
const ALREADY_IN_MATCH := "ALREADY_IN_MATCH"
