extends RefCounted
class_name BBBaseResult
## 모든 SDK 호출의 반환 타입. GDScript 엔 예외가 없어 C# SDK 의 BBBaseException 대신
## 이 객체로 성공/실패를 전달한다.
##
## 사용:
## [codeblock]
## var res := await BBBase.records.load_mine()
## if res.ok:
##     print(res.data)
## else:
##     push_warning(res.error_message)
##     if res.error_code == BBBaseErrorCodes.NOT_LOGGED_IN:
##         ...
## [/codeblock]

var ok: bool = false
## 성공 시 서버 응답의 data(보통 Dictionary/Array). 없거나 204 면 null.
var data: Variant = null
var error_code: String = ""
var error_message: String = ""
## 서버가 error.details 로 실어보낸 부가 정보(없으면 빈 Dictionary).
## 예) USER_BANNED → {"expiresAt": "2026-08-27T...Z" 또는 null, "reason": "..."}
##     IDENTITY_ALREADY_LINKED → {"conflictUserId": "...", "conflictLastLoginAt": "..."}
var error_details: Dictionary = {}
## HTTP 상태코드. 클라이언트 합성 에러(네트워크 등)는 0.
var status: int = 0
var is_network_error: bool = false
## 디버깅용 원본 응답 본문.
var raw_body: String = ""
## 응답을 받은 시각(유닉스 ms, 성공 응답만). 서버 시계 추정(BBBaseServerClock)에 쓴다.
var received_at_ms: float = 0.0


static func success(p_data: Variant, p_status: int = 200, p_raw: String = "") -> BBBaseResult:
	var r := BBBaseResult.new()
	r.ok = true
	r.data = p_data
	r.status = p_status
	r.raw_body = p_raw
	return r


static func failure(p_code: String, p_message: String, p_status: int = 0, p_network := false, p_raw := "", p_details: Dictionary = {}) -> BBBaseResult:
	var r := BBBaseResult.new()
	r.ok = false
	r.error_code = p_code
	r.error_message = p_message
	r.status = p_status
	r.is_network_error = p_network
	r.raw_body = p_raw
	r.error_details = p_details
	return r


static func network(p_message: String) -> BBBaseResult:
	return failure(BBBaseErrorCodes.NETWORK_ERROR, p_message, 0, true, "")


## 429 RATE_LIMIT_EXCEEDED 에서 다시 해도 되는 때까지 남은 초(error_details.retryAfterSec, 없으면 Retry-After 헤더).
## 알 수 없으면 -1. SDK 는 이 값으로 자동 재시도하지 않는다 — 안내·대기는 호출자가 정한다(1.16.0+).
func retry_after_sec() -> int:
	var v: Variant = error_details.get("retryAfterSec")
	if v is int or v is float:
		return int(v)
	return -1


## load_*/delete_* 가 404/NOT_FOUND 를 "없음"(ok=true, data=null)으로 다룰지 판단.
func is_not_found() -> bool:
	return status == 404 \
		or error_code == BBBaseErrorCodes.RECORD_NOT_FOUND \
		or error_code == BBBaseErrorCodes.ENTITY_RECORD_NOT_FOUND
