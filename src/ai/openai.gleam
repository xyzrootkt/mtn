import db
import gleam/dynamic/decode
import gleam/http
import gleam/http/request
import gleam/httpc
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import types

const max_tool_iterations = 5

pub type ToolCall {
  ToolCall(id: String, name: String, arguments: String)
}

pub type ToolParameter {
  ToolParameter(
    name: String,
    param_type: String,
    description: String,
    required: Bool,
  )
}

pub type ToolDefinition {
  ToolDefinition(
    name: String,
    description: String,
    parameters: List(ToolParameter),
  )
}

pub type ApiMessage {
  ChatMsg(role: String, content: String)
  AssistantToolCallMsg(content: Option(String), tool_calls: List(ToolCall))
  ToolResultMsg(tool_call_id: String, content: String)
}

pub type ChatResponse {
  FinalReply(String)
  ToolCallsReply(content: Option(String), tool_calls: List(ToolCall))
}

type RawChoiceMessage {
  RawChoiceMessage(content: Option(String), tool_calls: Option(List(ToolCall)))
}

fn tool_call_decoder() -> decode.Decoder(ToolCall) {
  use id <- decode.field("id", decode.string)
  use name <- decode.subfield(["function", "name"], decode.string)
  use arguments <- decode.optional_field("function", "{}", {
    use args <- decode.optional_field(
      "arguments",
      Some("{}"),
      decode.optional(decode.string),
    )
    decode.success(option.unwrap(args, "{}"))
  })
  decode.success(ToolCall(id:, name:, arguments:))
}

fn choice_message_decoder() -> decode.Decoder(List(RawChoiceMessage)) {
  let msg_decoder = {
    use content <- decode.optional_field(
      "content",
      None,
      decode.optional(decode.string),
    )
    use tool_calls <- decode.optional_field(
      "tool_calls",
      None,
      decode.optional(decode.list(tool_call_decoder())),
    )
    decode.success(RawChoiceMessage(content:, tool_calls:))
  }

  let choice_decoder = {
    use message <- decode.field("message", msg_decoder)
    decode.success(message)
  }

  use choices <- decode.field("choices", decode.list(choice_decoder))
  decode.success(choices)
}

pub fn parse_chat_response(body: String) -> Result(ChatResponse, String) {
  case json.parse(from: body, using: choice_message_decoder()) {
    Ok([RawChoiceMessage(content:, tool_calls: Some([_, ..] as calls)), ..]) ->
      Ok(ToolCallsReply(content:, tool_calls: calls))

    Ok([RawChoiceMessage(content: Some(text), ..), ..]) ->
      case string.trim(text) {
        "" -> {
          io.println_error("AI returned blank content: " <> body)
          Error("Empty AI response")
        }
        trimmed -> Ok(FinalReply(trimmed))
      }

    Ok([RawChoiceMessage(content: None, ..), ..]) -> {
      io.println_error("AI returned null content without tool calls: " <> body)
      Error("Empty AI response")
    }

    Ok([]) -> {
      io.println_error("AI returned empty choices: " <> body)
      Error("Empty AI response")
    }

    Error(_) -> {
      io.println_error("Failed to parse response body: " <> body)
      Error("Failed to parse AI response")
    }
  }
}

fn format_tool_signature(tool: ToolDefinition) -> String {
  let params =
    tool.parameters
    |> list.map(fn(p) {
      case p.required {
        True -> p.name
        False -> p.name <> "?"
      }
    })
    |> string.join(", ")

  "- " <> tool.name <> "(" <> params <> "): " <> tool.description
}

pub fn build_system_prompt_with_tools(
  system_prompt: String,
  channel_context: List(String),
  tools: List(ToolDefinition),
) -> String {
  let base = string.trim(system_prompt)
  let tools_block = case tools {
    [] -> ""
    _ ->
      "Available tools:\n"
      <> string.join(list.map(tools, format_tool_signature), "\n")
      <> "\nUse these tools when helpful instead of guessing. Channel messages include [id:<message_id>] for targeting messages. Restricted actions (pin, unpin, delete, clear) queue confirmation for the user."
  }
  let context_block = case channel_context {
    [] -> ""
    lines ->
      "Recent messages in this channel (oldest to newest):\n"
      <> string.join(lines, "\n")
  }

  [base, tools_block, context_block]
  |> list.filter(fn(part) { part != "" })
  |> string.join("\n\n")
}

pub fn build_system_prompt(
  system_prompt: String,
  channel_context: List(String),
) -> String {
  build_system_prompt_with_tools(system_prompt, channel_context, [])
}

fn encode_tool_call(call: ToolCall) -> json.Json {
  json.object([
    #("id", json.string(call.id)),
    #("type", json.string("function")),
    #(
      "function",
      json.object([
        #("name", json.string(call.name)),
        #("arguments", json.string(call.arguments)),
      ]),
    ),
  ])
}

fn encode_api_message(msg: ApiMessage) -> json.Json {
  case msg {
    ChatMsg(role:, content:) ->
      json.object([
        #("role", json.string(role)),
        #("content", json.string(content)),
      ])

    AssistantToolCallMsg(content:, tool_calls:) ->
      json.object([
        #("role", json.string("assistant")),
        #("content", json.nullable(content, of: json.string)),
        #("tool_calls", json.array(tool_calls, of: encode_tool_call)),
      ])

    ToolResultMsg(tool_call_id:, content:) ->
      json.object([
        #("role", json.string("tool")),
        #("tool_call_id", json.string(tool_call_id)),
        #("content", json.string(content)),
      ])
  }
}

fn encode_tool_definition(tool: ToolDefinition) -> json.Json {
  let properties =
    list.map(tool.parameters, fn(p) {
      #(
        p.name,
        json.object([
          #("type", json.string(p.param_type)),
          #("description", json.string(p.description)),
        ]),
      )
    })

  let required =
    tool.parameters
    |> list.filter(fn(p) { p.required })
    |> list.map(fn(p) { p.name })

  json.object([
    #("type", json.string("function")),
    #(
      "function",
      json.object([
        #("name", json.string(tool.name)),
        #("description", json.string(tool.description)),
        #(
          "parameters",
          json.object([
            #("type", json.string("object")),
            #("properties", json.object(properties)),
            #("required", json.array(required, of: json.string)),
          ]),
        ),
      ]),
    ),
  ])
}

fn initial_messages(
  api: types.AiAPI,
  history: List(db.ChatMessage),
  channel_context: List(String),
  tools: List(ToolDefinition),
) -> List(ApiMessage) {
  let history_msgs =
    list.map(history, fn(m) { ChatMsg(role: m.role, content: m.content) })

  case
    build_system_prompt_with_tools(api.system_prompt, channel_context, tools)
  {
    "" -> history_msgs
    system -> [ChatMsg(role: "system", content: system), ..history_msgs]
  }
}

pub fn build_request_body_with_tools(
  model: String,
  messages: List(ApiMessage),
  tools: List(ToolDefinition),
) -> String {
  let base_fields = [
    #("model", json.string(model)),
    #("messages", json.array(messages, of: encode_api_message)),
    #("stream", json.bool(False)),
  ]

  let fields = case tools {
    [] -> base_fields
    _ ->
      list.append(base_fields, [
        #("tools", json.array(tools, of: encode_tool_definition)),
        #("tool_choice", json.string("auto")),
      ])
  }

  json.object(fields)
  |> json.to_string
}

pub fn build_request_body(
  api: types.AiAPI,
  history: List(db.ChatMessage),
  channel_context: List(String),
) -> String {
  initial_messages(api, history, channel_context, [])
  |> build_request_body_with_tools(api.model, _, [])
}

fn send_completion(
  api: types.AiAPI,
  messages: List(ApiMessage),
  tools: List(ToolDefinition),
) -> Result(ChatResponse, String) {
  let body = build_request_body_with_tools(api.model, messages, tools)
  use req <- result.try(
    request.to(api.url <> "/chat/completions")
    |> result.replace_error("Invalid API URL"),
  )

  let req =
    req
    |> request.set_method(http.Post)
    |> request.set_header("content-type", "application/json")
    |> request.set_header("authorization", "Bearer " <> api.key)
    |> request.set_body(body)

  case httpc.send(req) {
    Error(_) -> Error("HTTP request failed")

    Ok(response) ->
      case response.status >= 200 && response.status < 300 {
        True -> parse_chat_response(response.body)
        False -> {
          io.println_error(
            "AI HTTP "
            <> int.to_string(response.status)
            <> ": "
            <> response.body,
          )
          Error("API returned HTTP " <> int.to_string(response.status))
        }
      }
  }
}

fn run_tool_loop(
  api: types.AiAPI,
  messages: List(ApiMessage),
  tools: List(ToolDefinition),
  execute_tool: fn(ToolCall) -> String,
  remaining: Int,
) -> Result(String, String) {
  let active_tools = case remaining > 0 {
    True -> tools
    False -> []
  }

  use response <- result.try(send_completion(api, messages, active_tools))

  case response {
    FinalReply(text) -> Ok(text)

    ToolCallsReply(content:, tool_calls:) ->
      case remaining > 0 {
        False -> Error("Tool call limit reached")
        True -> {
          let tool_results =
            list.map(tool_calls, fn(call) {
              let output = execute_tool(call)
              ToolResultMsg(tool_call_id: call.id, content: output)
            })

          let next_messages =
            messages
            |> list.append([AssistantToolCallMsg(content:, tool_calls:)])
            |> list.append(tool_results)

          run_tool_loop(api, next_messages, tools, execute_tool, remaining - 1)
        }
      }
  }
}

pub fn chat_with_tools(
  api: types.AiAPI,
  history: List(db.ChatMessage),
  channel_context: List(String),
  tools: List(ToolDefinition),
  execute_tool: fn(ToolCall) -> String,
) -> Result(String, String) {
  let messages = initial_messages(api, history, channel_context, tools)
  run_tool_loop(api, messages, tools, execute_tool, max_tool_iterations)
}

pub fn chat(
  api: types.AiAPI,
  history: List(db.ChatMessage),
  channel_context: List(String),
) -> Result(String, String) {
  chat_with_tools(api, history, channel_context, [], fn(_) { "" })
}
