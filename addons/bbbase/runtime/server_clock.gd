extends RefCounted
class_name BBBaseServerClock
## 서버 시계 추정 — 매치·대기열 응답의 serverTime 으로 "서버 시각 − 내 시각"(offset)을 잰다.
## 턴 카운트다운은 기기 시계가 아니라 [method remaining_ms] 로 그린다(기기 시계가 몇 분 틀려도 맞는다).
##
## 응답을 받은 내 시각 L 과 서버가 응답을 만든 시각 S 사이에는 내려오는 지연 d 가 있어 표본
## S − L = offset − d 는 늘 실제 offset 보다 작거나 같다. 그래서 최근 표본들의 [b]최댓값[/b]을 쓴다
## (지연이 가장 작았던 응답이 가장 정확하다). long-poll 응답도 그대로 표본이 된다.
##
## [codeblock]
## var left := BBBase.clock.remaining_ms(update.get("deadlineAt"))   # -1 = 타이머 없음
## $Timer.text = "%d초" % ceili(left / 1000.0) if left >= 0 else ""
## [/codeblock]

const MAX_SAMPLES := 20

var _samples: Array[float] = []
var _offset_ms := 0.0


## 서버 시각 − 내 시각(ms). 표본이 없으면 0.
func offset_ms() -> float:
	return _offset_ms


## 응답의 serverTime(ISO 8601)과 받은 시각(유닉스 ms)을 기록한다. 둘 중 하나라도 없으면 무시.
func observe(server_time: Variant, received_at_ms: float) -> void:
	if not (server_time is String) or received_at_ms <= 0.0:
		return
	var s := parse_iso_ms(server_time)
	if s < 0.0:
		return
	_samples.append(s - received_at_ms)
	if _samples.size() > MAX_SAMPLES:
		_samples.pop_front()
	_offset_ms = _samples.max()


## 지금 서버 시각 추정(유닉스 ms).
func now_ms() -> float:
	return Time.get_unix_time_from_system() * 1000.0 + _offset_ms


## 마감(ISO)까지 남은 ms(0 이상). deadline 이 없거나(null/"") 읽을 수 없으면 -1.
func remaining_ms(deadline_at: Variant) -> int:
	if not (deadline_at is String):
		return -1
	var d := parse_iso_ms(deadline_at)
	if d < 0.0:
		return -1
	return maxi(0, int(d - now_ms()))


## "2026-10-23T10:52:54.770Z" → 유닉스 ms. 서버는 항상 UTC(Z) 로 준다. 실패하면 -1.
static func parse_iso_ms(iso: String) -> float:
	var s := iso.strip_edges()
	if s.ends_with("Z"):
		s = s.substr(0, s.length() - 1)
	var ms := 0.0
	var dot := s.find(".")
	if dot >= 0:
		var frac := s.substr(dot + 1)
		if not frac.is_valid_int():
			return -1.0
		ms = ("0." + frac).to_float() * 1000.0
		s = s.substr(0, dot)
	if s.length() != 19 or s[10] != "T":
		return -1.0
	return Time.get_unix_time_from_datetime_string(s) * 1000.0 + ms
