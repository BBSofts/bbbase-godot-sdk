extends RefCounted
class_name BBBaseCancelToken
## 진행 중인 요청·대기를 끊는 토큰. long-poll(matches.wait_events, matchmaking.wait_match 등)에 넘기고
## 화면을 떠날 때 [method cancel] 을 부르면 그 요청이 바로 끝나고 결과는 error_code = ABORTED 다.
##
## [codeblock]
## var token := BBBaseCancelToken.new()
## var res := await BBBase.matchmaking.find_match("tictactoe", token)   # 다른 곳에서 token.cancel()
## [/codeblock]

## [method cancel] 이 처음 불릴 때 한 번 방출.
signal cancel_requested

var _cancelled := false


func cancel() -> void:
	if _cancelled:
		return
	_cancelled = true
	cancel_requested.emit()


func is_cancelled() -> bool:
	return _cancelled
