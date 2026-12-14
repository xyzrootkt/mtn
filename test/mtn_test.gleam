import ai/openai
import ai/tools
import commands/registry
import db
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import sqlight
import types

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn db_save_and_get_recent_chronological_test() {
  let assert Ok(conn) = db.connect(":memory:")

  let assert Ok(Nil) = db.save_message(conn, "chan_1", "user", "first")
  let assert Ok(Nil) = db.save_message(conn, "chan_1", "assistant", "second")
  let assert Ok(Nil) = db.save_message(conn, "chan_1", "user", "third")
  let assert Ok(Nil) = db.save_message(conn, "chan_2", "user", "other")

  let assert Ok(recent) = db.get_recent_messages(conn, "chan_1", 2)
  assert recent
    == [
      db.ChatMessage(role: "assistant", content: "second"),
      db.ChatMessage(role: "user", content: "third"),
    ]

  let assert Ok(other) = db.get_recent_messages(conn, "chan_2", 10)
  assert other == [db.ChatMessage(role: "user", content: "other")]

  let assert Ok(Nil) = sqlight.close(conn)
}

pub fn db_clear_history_is_channel_scoped_test() {
  let assert Ok(conn) = db.connect(":memory:")

  let assert Ok(Nil) = db.save_message(conn, "chan_1", "user", "hello")
  let assert Ok(Nil) = db.save_message(conn, "chan_2", "user", "keep me")

  let assert Ok(Nil) = db.clear_history(conn, "chan_1")

  let assert Ok(cleared) = db.get_recent_messages(conn, "chan_1", 10)
  assert cleared == []

  let assert Ok(kept) = db.get_recent_messages(conn, "chan_2", 10)
  assert kept == [db.ChatMessage(role: "user", content: "keep me")]

  let assert Ok(Nil) = sqlight.close(conn)
}

pub fn openai_build_request_body_uses_chat_history_test() {
  let api =
    types.AiAPI(
      key: "k",
      model: "test-model",
      url: "https://example.com",
      system_prompt: "You are concise.",
    )
  let history = [
    db.ChatMessage(role: "user", content: "hi"),
    db.ChatMessage(role: "assistant", content: "hello!"),
  ]

  let body = openai.build_request_body(api, history, ["alice: hey there"])

  assert string.contains(body, "\"model\":\"test-model\"")
  assert string.contains(body, "\"role\":\"system\"")
  assert string.contains(body, "You are concise.")
  assert string.contains(body, "alice: hey there")
  assert string.contains(body, "\"role\":\"user\"")
  assert string.contains(body, "\"content\":\"hi\"")
  assert string.contains(body, "\"role\":\"assistant\"")
  assert string.contains(body, "\"content\":\"hello!\"")
}

pub fn openai_build_system_prompt_combines_parts_test() {
  assert openai.build_system_prompt("", []) == ""
  assert openai.build_system_prompt("  Be helpful.  ", []) == "Be helpful."
  assert openai.build_system_prompt("", ["bob: sup"])
    == "Recent messages in this channel (oldest to newest):\nbob: sup"
  assert openai.build_system_prompt("Be helpful.", ["bob: sup", "alice: yo"])
    == "Be helpful.\n\nRecent messages in this channel (oldest to newest):\nbob: sup\nalice: yo"
}

pub fn openai_build_request_body_omits_empty_system_prompt_test() {
  let api =
    types.AiAPI(
      key: "k",
      model: "test-model",
      url: "https://example.com",
      system_prompt: "   ",
    )
  let history = [db.ChatMessage(role: "user", content: "hi")]

  let body = openai.build_request_body(api, history, [])
  assert !string.contains(body, "\"role\":\"system\"")
}

pub fn registry_includes_clear_command_test() {
  let names = list.map(registry.all(), fn(cmd) { cmd.name })
  assert list.contains(names, "ping")
  assert list.contains(names, "help")
  assert list.contains(names, "clear")
  assert list.contains(names, "confirm")
  assert list.contains(names, "cancel")
}

pub fn db_notes_crud_and_search_test() {
  let assert Ok(conn) = db.connect(":memory:")

  let assert Ok(Nil) = db.save_note(conn, "chan_1", "deploy", "Run gleam run")
  let assert Ok(Nil) = db.save_note(conn, "chan_1", "deploy", "Use ./run.sh")
  let assert Ok(Nil) =
    db.save_note(conn, "chan_1", "100%_ok", "Percent literal")
  let assert Ok(Nil) = db.save_note(conn, "chan_2", "deploy", "Other channel")

  let assert Ok(all_c1) = db.get_notes(conn, "chan_1", "", 10)
  assert list.length(all_c1) == 2

  let assert Ok(found) = db.get_notes(conn, "chan_1", "100%", 10)
  assert list.length(found) == 1
  let assert [db.Note(key: "100%_ok", content: "Percent literal", ..)] = found

  let assert Ok(True) = db.delete_note(conn, "chan_1", "deploy")
  let assert Ok(False) = db.delete_note(conn, "chan_1", "deploy")

  let assert Ok(Nil) = sqlight.close(conn)
}

pub fn db_pending_actions_lifecycle_test() {
  let assert Ok(conn) = db.connect(":memory:")

  let assert Ok(id1) =
    db.create_pending_action(
      conn,
      "chan_1",
      "user_1",
      "pin_message",
      "12345",
      "pin message 12345",
    )
  let assert Ok(Some(action)) =
    db.get_latest_pending_action(conn, "chan_1", "user_1")
  assert action.id == id1
  assert action.action_type == "pin_message"
  assert action.payload == "12345"

  let assert Ok(None) =
    db.get_latest_pending_action(conn, "chan_1", "other_user")

  let assert Ok(Nil) = db.delete_pending_action(conn, id1)
  let assert Ok(None) = db.get_latest_pending_action(conn, "chan_1", "user_1")

  let assert Ok(_) =
    db.create_pending_action(conn, "chan_1", "user_1", "clear_history", "", "c")
  let assert Ok(1) = db.clear_pending_actions(conn, "chan_1", "user_1")

  let assert Ok(Nil) = sqlight.close(conn)
}

pub fn openai_tool_calling_encode_and_parse_test() {
  let body =
    openai.build_request_body_with_tools(
      "test-model",
      [
        openai.ChatMsg(role: "user", content: "What time is it?"),
        openai.AssistantToolCallMsg(content: None, tool_calls: [
          openai.ToolCall(
            id: "call_1",
            name: "get_current_time",
            arguments: "{}",
          ),
        ]),
        openai.ToolResultMsg(
          tool_call_id: "call_1",
          content: "UTC: 2026-12-14T18:30:00Z",
        ),
      ],
      tools.definitions(),
    )

  assert string.contains(body, "\"tools\":[")
  assert string.contains(body, "\"tool_choice\":\"auto\"")
  assert string.contains(body, "\"get_current_time\"")
  assert string.contains(body, "\"role\":\"tool\"")
  assert string.contains(body, "\"tool_call_id\":\"call_1\"")

  let sys =
    openai.build_system_prompt_with_tools(
      "You are MTN.",
      ["[id:123] alice: check time"],
      tools.definitions(),
    )
  assert string.contains(sys, "You are MTN.")
  assert string.contains(sys, "Available tools:")
  assert string.contains(sys, "- get_current_time():")
  assert string.contains(sys, "- web_search(query):")
  assert string.contains(
    sys,
    "Recent messages in this channel (oldest to newest):",
  )

  let sys =
    openai.build_system_prompt_with_tools(
      "You are MTN.",
      ["[id:123] alice: check time"],
      tools.definitions(),
    )
  assert string.contains(sys, "You are MTN.")
  assert string.contains(sys, "Available tools:")
  assert string.contains(sys, "- get_current_time():")
  assert string.contains(sys, "- web_search(query):")
  assert string.contains(sys, "Recent messages in this channel (oldest to newest):")

  let tool_resp =
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":null,\"tool_calls\":[{\"id\":\"call_42\",\"type\":\"function\",\"function\":{\"name\":\"web_search\",\"arguments\":\"{\\\"query\\\":\\\"gleam lang\\\"}\"}}]}}]}"
  assert openai.parse_chat_response(tool_resp)
    == Ok(
      openai.ToolCallsReply(content: None, tool_calls: [
        openai.ToolCall(
          id: "call_42",
          name: "web_search",
          arguments: "{\"query\":\"gleam lang\"}",
        ),
      ]),
    )

  let text_resp =
    "{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"It is 18:30 UTC.\"}}]}"
  assert openai.parse_chat_response(text_resp)
    == Ok(openai.FinalReply("It is 18:30 UTC."))
}

pub fn tools_validate_public_url_blocks_private_hosts_test() {
  let assert Ok(_) = tools.validate_public_url("https://gleam.run/docs")
  let assert Error(_) = tools.validate_public_url("file:///etc/passwd")
  let assert Error(_) = tools.validate_public_url("http://localhost:8080")
  let assert Error(_) = tools.validate_public_url("http://127.0.0.1/admin")
  let assert Error(_) = tools.validate_public_url("http://192.168.1.10/")
  let assert Error(_) = tools.validate_public_url("http://10.0.0.1/")
  let assert Error(_) = tools.validate_public_url("http://172.16.5.1/")
  let assert Error(_) = tools.validate_public_url("http://[::1]:3000/")
}

pub fn tools_parse_duckduckgo_html_test() {
  let sample =
    "<div class=\"result\"><a class=\"result__a\" href=\"//duckduckgo.com/l/?uddg=https%3A%2F%2Fgleam.run%2F&amp;rut=1\">Gleam <b>Language</b></a><a class=\"result__snippet\">A friendly language for building type-safe systems.</a></div>"

  assert tools.parse_duckduckgo_html(sample)
    == [
      #(
        "Gleam Language",
        "https://gleam.run/",
        "A friendly language for building type-safe systems.",
      ),
    ]
}

pub fn tools_authorization_respects_admin_ids_test() {
  let assert Ok(conn) = db.connect(":memory:")
  let ai = types.AiAPI("k", "m", "u", "s")
  let open_cfg = types.Config("t", "!", "bot", [], conn, ai)
  let restricted_cfg = types.Config("t", "!", "bot", ["admin_1"], conn, ai)

  assert tools.is_authorized(open_cfg, "anyone") == True
  assert tools.is_authorized(restricted_cfg, "admin_1") == True
  assert tools.is_authorized(restricted_cfg, "other") == False

  let assert Ok(Nil) = sqlight.close(conn)
}
