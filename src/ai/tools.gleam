import ai/openai.{
  type ToolCall, type ToolDefinition, ToolDefinition, ToolParameter,
}
import db
import gleam/dynamic/decode
import gleam/float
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
import gleam/time/duration
import gleam/time/timestamp
import gleam/uri
import glyde/api
import glyde/field
import glyde/id
import glyde/message
import types

const max_fetch_chars = 4000

const max_search_results = 5

const http_timeout_ms = 10_000

pub type ToolContext {
  ToolContext(cfg: types.Config, client: api.Api, msg: message.Message)
}

pub fn definitions() -> List(ToolDefinition) {
  [
    ToolDefinition(
      name: "get_current_time",
      description: "Get the current UTC date/time and Unix timestamp.",
      parameters: [],
    ),
    ToolDefinition(
      name: "web_search",
      description: "Search the web using DuckDuckGo and return top results.",
      parameters: [
        ToolParameter(
          name: "query",
          param_type: "string",
          description: "The search query.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "fetch_url",
      description: "Fetch text content from a public HTTP/HTTPS URL.",
      parameters: [
        ToolParameter(
          name: "url",
          param_type: "string",
          description: "The http:// or https:// URL to fetch.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "remember_note",
      description: "Save or update a persistent note in SQLite for this channel.",
      parameters: [
        ToolParameter(
          name: "key",
          param_type: "string",
          description: "Short unique name/key for the note.",
          required: True,
        ),
        ToolParameter(
          name: "content",
          param_type: "string",
          description: "The content to remember.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "recall_notes",
      description: "Search or list persistent notes saved in SQLite for this channel.",
      parameters: [
        ToolParameter(
          name: "query",
          param_type: "string",
          description: "Optional search text; leave empty to list recent notes.",
          required: False,
        ),
      ],
    ),
    ToolDefinition(
      name: "forget_note",
      description: "Delete a saved note by key from SQLite for this channel.",
      parameters: [
        ToolParameter(
          name: "key",
          param_type: "string",
          description: "The key of the note to delete.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "react_to_message",
      description: "Add a Unicode emoji reaction to a message in this channel.",
      parameters: [
        ToolParameter(
          name: "emoji",
          param_type: "string",
          description: "A single Unicode emoji such as 👍 or 🔥.",
          required: True,
        ),
        ToolParameter(
          name: "message_id",
          param_type: "string",
          description: "Target message ID; defaults to the triggering message.",
          required: False,
        ),
      ],
    ),
    ToolDefinition(
      name: "get_pins",
      description: "List pinned messages in the current Discord channel.",
      parameters: [],
    ),
    ToolDefinition(
      name: "pin_message",
      description: "Request confirmation to pin a message in this channel (restricted/confirmed).",
      parameters: [
        ToolParameter(
          name: "message_id",
          param_type: "string",
          description: "Target message ID; uses replied-to message if omitted.",
          required: False,
        ),
      ],
    ),
    ToolDefinition(
      name: "unpin_message",
      description: "Request confirmation to unpin a message in this channel (restricted/confirmed).",
      parameters: [
        ToolParameter(
          name: "message_id",
          param_type: "string",
          description: "The Discord message ID to unpin.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "delete_message",
      description: "Request confirmation to delete a message in this channel (restricted/confirmed).",
      parameters: [
        ToolParameter(
          name: "message_id",
          param_type: "string",
          description: "The Discord message ID to delete.",
          required: True,
        ),
      ],
    ),
    ToolDefinition(
      name: "clear_history",
      description: "Request confirmation to clear AI chat history for this channel (restricted/confirmed).",
      parameters: [],
    ),
  ]
}

pub fn is_authorized(cfg: types.Config, user_id: String) -> Bool {
  case cfg.admin_ids {
    [] -> True
    admins -> list.contains(admins, user_id)
  }
}

pub fn execute(ctx: ToolContext, call: ToolCall) -> String {
  io.println("Executing AI tool: " <> call.name)

  case call.name {
    "get_current_time" -> tool_get_current_time()
    "web_search" -> tool_web_search(ctx.cfg, call.arguments)
    "fetch_url" -> tool_fetch_url(ctx.cfg, call.arguments)
    "remember_note" -> tool_remember_note(ctx, call.arguments)
    "recall_notes" -> tool_recall_notes(ctx, call.arguments)
    "forget_note" -> tool_forget_note(ctx, call.arguments)
    "react_to_message" -> tool_react_to_message(ctx, call.arguments)
    "get_pins" -> tool_get_pins(ctx)
    "pin_message" -> tool_pin_message(ctx, call.arguments)
    "unpin_message" -> tool_unpin_message(ctx, call.arguments)
    "delete_message" -> tool_delete_message(ctx, call.arguments)
    "clear_history" -> tool_clear_history(ctx)
    unknown -> "Error: Unknown tool '" <> unknown <> "'."
  }
}

pub fn execute_confirmed_action(
  cfg: types.Config,
  client: api.Api,
  action: db.PendingAction,
) -> Result(String, String) {
  case is_authorized(cfg, action.user_id) {
    False -> Error("You are not authorized to execute this action.")
    True -> {
      use channel_id <- result.try(
        id.parse(action.channel_id)
        |> result.replace_error("Invalid stored channel ID."),
      )

      case action.action_type {
        "clear_history" ->
          case db.clear_history(cfg.db, action.channel_id) {
            Ok(_) -> Ok("Chat history cleared for this channel.")
            Error(err) ->
              Error("Failed to clear chat history: " <> string.inspect(err))
          }

        "pin_message" -> {
          use msg_id <- result.try(
            id.parse(action.payload)
            |> result.replace_error("Invalid message ID."),
          )
          case message.pin_id(client, channel_id, msg_id) {
            Ok(_) -> Ok("Pinned message `" <> action.payload <> "`.")
            Error(err) ->
              Error("Failed to pin message: " <> api.describe_failure(err))
          }
        }

        "unpin_message" -> {
          use msg_id <- result.try(
            id.parse(action.payload)
            |> result.replace_error("Invalid message ID."),
          )
          case message.unpin_id(client, channel_id, msg_id) {
            Ok(_) -> Ok("Unpinned message `" <> action.payload <> "`.")
            Error(err) ->
              Error("Failed to unpin message: " <> api.describe_failure(err))
          }
        }

        "delete_message" -> {
          use msg_id <- result.try(
            id.parse(action.payload)
            |> result.replace_error("Invalid message ID."),
          )
          case message.delete_id(client, channel_id, msg_id) {
            Ok(_) -> Ok("Deleted message `" <> action.payload <> "`.")
            Error(err) ->
              Error("Failed to delete message: " <> api.describe_failure(err))
          }
        }

        other -> Error("Unsupported pending action: " <> other)
      }
    }
  }
}

fn decode_required_string(
  args: String,
  field: String,
) -> Result(String, String) {
  let decoder = decode.at([field], decode.string)
  case json.parse(from: args, using: decoder) {
    Ok(val) ->
      case string.trim(val) {
        "" -> Error("Error: '" <> field <> "' must not be empty.")
        trimmed -> Ok(trimmed)
      }
    Error(_) ->
      Error("Error: Missing required string argument '" <> field <> "'.")
  }
}

fn decode_optional_string(args: String, field: String) -> Option(String) {
  let decoder = {
    use val <- decode.optional_field(
      field,
      None,
      decode.optional(decode.string),
    )
    decode.success(val)
  }
  case json.parse(from: args, using: decoder) {
    Ok(Some(val)) ->
      case string.trim(val) {
        "" -> None
        trimmed -> Some(trimmed)
      }
    _ -> None
  }
}

fn redact_secrets(cfg: types.Config, text: String) -> String {
  let step1 = case cfg.token {
    "" -> text
    token -> string.replace(text, each: token, with: "[REDACTED]")
  }
  case cfg.ai.key {
    "" -> step1
    key -> string.replace(step1, each: key, with: "[REDACTED]")
  }
}

fn tool_get_current_time() -> String {
  let now = timestamp.system_time()
  let rfc = timestamp.to_rfc3339(now, duration.seconds(0))
  let unix =
    now
    |> timestamp.to_unix_seconds()
    |> float.round()
    |> int.to_string()

  "UTC: " <> rfc <> " (unix: " <> unix <> ")"
}

fn tool_remember_note(ctx: ToolContext, args: String) -> String {
  case
    decode_required_string(args, "key"),
    decode_required_string(args, "content")
  {
    Error(err), _ | _, Error(err) -> err
    Ok(key), Ok(content) -> {
      let channel_id = id.to_string(ctx.msg.channel_id)
      case db.save_note(ctx.cfg.db, channel_id, key, content) {
        Ok(_) -> "Saved note '" <> key <> "'."
        Error(err) -> "Error saving note: " <> string.inspect(err)
      }
    }
  }
}

fn tool_recall_notes(ctx: ToolContext, args: String) -> String {
  let query = decode_optional_string(args, "query") |> option.unwrap("")
  let channel_id = id.to_string(ctx.msg.channel_id)

  case db.get_notes(ctx.cfg.db, channel_id, query, 10) {
    Ok([]) -> "No matching notes found."
    Ok(notes) ->
      notes
      |> list.map(fn(n) { "- " <> n.key <> ": " <> n.content })
      |> string.join("\n")
    Error(err) -> "Error recalling notes: " <> string.inspect(err)
  }
}

fn tool_forget_note(ctx: ToolContext, args: String) -> String {
  case decode_required_string(args, "key") {
    Error(err) -> err
    Ok(key) -> {
      let channel_id = id.to_string(ctx.msg.channel_id)
      case db.delete_note(ctx.cfg.db, channel_id, key) {
        Ok(True) -> "Deleted note '" <> key <> "'."
        Ok(False) -> "No note found with key '" <> key <> "'."
        Error(err) -> "Error deleting note: " <> string.inspect(err)
      }
    }
  }
}

fn tool_react_to_message(ctx: ToolContext, args: String) -> String {
  case decode_required_string(args, "emoji") {
    Error(err) -> err
    Ok(emoji) -> {
      let target = case decode_optional_string(args, "message_id") {
        None -> Ok(ctx.msg.id)
        Some(raw_id) ->
          id.parse(raw_id)
          |> result.replace_error(
            "Error: Invalid message_id '" <> raw_id <> "'.",
          )
      }

      case target {
        Error(err) -> err
        Ok(msg_id) ->
          case
            message.react_id(
              ctx.client,
              ctx.msg.channel_id,
              msg_id,
              message.unicode_emoji(emoji),
            )
          {
            Ok(_) -> "Added reaction " <> emoji <> "."
            Error(err) -> "Error adding reaction: " <> api.describe_failure(err)
          }
      }
    }
  }
}

fn tool_get_pins(ctx: ToolContext) -> String {
  case
    message.pins(ctx.client, ctx.msg.channel_id, before: None, limit: Some(10))
  {
    Ok(pin_list) ->
      case pin_list.items {
        [] -> "There are no pinned messages in this channel."
        items ->
          items
          |> list.map(fn(pin) {
            let m = pin.message
            let author = case m.author.global_name {
              Some(name) if name != "" -> name
              _ -> m.author.username
            }
            "[id:" <> id.to_string(m.id) <> "] " <> author <> ": " <> m.content
          })
          |> string.join("\n")
      }
    Error(err) -> "Error fetching pins: " <> api.describe_failure(err)
  }
}

fn request_confirmation(
  ctx: ToolContext,
  action_type: String,
  payload: String,
  summary: String,
) -> String {
  let user_id = id.to_string(ctx.msg.author.id)
  let channel_id = id.to_string(ctx.msg.channel_id)

  case is_authorized(ctx.cfg, user_id) {
    False ->
      "Permission denied: only configured admins may run '"
      <> action_type
      <> "'."
    True ->
      case
        db.create_pending_action(
          ctx.cfg.db,
          channel_id,
          user_id,
          action_type,
          payload,
          summary,
        )
      {
        Ok(_) ->
          "Confirmation required from <@"
          <> user_id
          <> ">: tell the user to run `"
          <> ctx.cfg.prefix
          <> "confirm` to "
          <> summary
          <> ", or `"
          <> ctx.cfg.prefix
          <> "cancel` to abort (expires in 5 minutes)."
        Error(err) -> "Error queuing confirmation: " <> string.inspect(err)
      }
  }
}

fn resolve_target_message_id(
  ctx: ToolContext,
  args: String,
) -> Result(String, String) {
  case decode_optional_string(args, "message_id") {
    Some(raw_id) ->
      id.parse(raw_id)
      |> result.map(id.to_string)
      |> result.replace_error("Error: Invalid message_id '" <> raw_id <> "'.")
    None ->
      case ctx.msg.referenced_message {
        field.Present(ref) -> Ok(id.to_string(ref.id))
        field.Null | field.Absent ->
          Error("Error: Missing 'message_id' and message is not a reply.")
      }
  }
}

fn tool_pin_message(ctx: ToolContext, args: String) -> String {
  case resolve_target_message_id(ctx, args) {
    Error(err) -> err
    Ok(msg_id) ->
      request_confirmation(
        ctx,
        "pin_message",
        msg_id,
        "pin message `" <> msg_id <> "`",
      )
  }
}

fn tool_unpin_message(ctx: ToolContext, args: String) -> String {
  case decode_required_string(args, "message_id") {
    Error(err) -> err
    Ok(raw_id) ->
      case id.parse(raw_id) {
        Error(_) -> "Error: Invalid message_id '" <> raw_id <> "'."
        Ok(msg_id) -> {
          let id_str = id.to_string(msg_id)
          request_confirmation(
            ctx,
            "unpin_message",
            id_str,
            "unpin message `" <> id_str <> "`",
          )
        }
      }
  }
}

fn tool_delete_message(ctx: ToolContext, args: String) -> String {
  case decode_required_string(args, "message_id") {
    Error(err) -> err
    Ok(raw_id) ->
      case id.parse(raw_id) {
        Error(_) -> "Error: Invalid message_id '" <> raw_id <> "'."
        Ok(msg_id) -> {
          let id_str = id.to_string(msg_id)
          request_confirmation(
            ctx,
            "delete_message",
            id_str,
            "delete message `" <> id_str <> "`",
          )
        }
      }
  }
}

fn tool_clear_history(ctx: ToolContext) -> String {
  request_confirmation(
    ctx,
    "clear_history",
    "",
    "clear AI chat history for this channel",
  )
}

fn is_private_ipv4(host: String) -> Bool {
  case string.split(host, ".") {
    [a, b, c, d] ->
      case int.parse(a), int.parse(b), int.parse(c), int.parse(d) {
        Ok(o1), Ok(o2), Ok(o3), Ok(o4)
          if o1 >= 0
          && o1 <= 255
          && o2 >= 0
          && o2 <= 255
          && o3 >= 0
          && o3 <= 255
          && o4 >= 0
          && o4 <= 255
        ->
          o1 == 0
          || o1 == 10
          || o1 == 127
          || { o1 == 169 && o2 == 254 }
          || { o1 == 172 && o2 >= 16 && o2 <= 31 }
          || { o1 == 192 && o2 == 168 }
          || { o1 == 100 && o2 >= 64 && o2 <= 127 }
        _, _, _, _ -> False
      }
    _ -> False
  }
}

pub fn validate_public_url(raw_url: String) -> Result(uri.Uri, String) {
  use parsed <- result.try(
    uri.parse(raw_url) |> result.replace_error("Error: Invalid URL."),
  )
  use scheme <- result.try(case parsed.scheme {
    Some("http") -> Ok("http")
    Some("https") -> Ok("https")
    _ -> Error("Error: URL must use http:// or https://.")
  })
  let _ = scheme
  use host <- result.try(case parsed.host {
    Some(h) if h != "" -> Ok(string.lowercase(h))
    _ -> Error("Error: URL is missing a host.")
  })

  let blocked_host =
    host == "localhost"
    || string.ends_with(host, ".localhost")
    || string.ends_with(host, ".local")
    || string.ends_with(host, ".internal")
    || host == "::1"
    || host == "[::1]"
    || host == "::"
    || string.starts_with(host, "fe80:")
    || string.starts_with(host, "[fe80:")
    || string.starts_with(host, "fc")
    || string.starts_with(host, "fd")
    || string.starts_with(host, "[fc")
    || string.starts_with(host, "[fd")
    || is_private_ipv4(host)

  case blocked_host {
    True -> Error("Error: Private or local URLs are not allowed.")
    False -> Ok(parsed)
  }
}

fn http_get(raw_url: String) -> Result(String, String) {
  case request.to(raw_url) {
    Error(_) -> Error("Error: Invalid URL.")
    Ok(req) -> {
      let req =
        req
        |> request.set_method(http.Get)
        |> request.set_header(
          "user-agent",
          "Mozilla/5.0 (compatible; mtn-bot/1.0)",
        )
      let http_cfg =
        httpc.configure()
        |> httpc.timeout(http_timeout_ms)

      case httpc.dispatch(http_cfg, req) {
        Error(_) -> Error("Error: HTTP request failed or timed out.")
        Ok(resp) ->
          case resp.status >= 200 && resp.status < 300 {
            True -> Ok(resp.body)
            False -> Error("Error: HTTP " <> int.to_string(resp.status))
          }
      }
    }
  }
}

fn tool_fetch_url(cfg: types.Config, args: String) -> String {
  case decode_required_string(args, "url") {
    Error(err) -> err
    Ok(raw_url) ->
      case validate_public_url(raw_url) {
        Error(err) -> err
        Ok(_) ->
          case http_get(raw_url) {
            Error(err) -> err
            Ok(body) ->
              body
              |> strip_html()
              |> normalize_whitespace()
              |> redact_secrets(cfg, _)
              |> truncate_text(max_fetch_chars)
          }
      }
  }
}

fn tool_web_search(cfg: types.Config, args: String) -> String {
  case decode_required_string(args, "query") {
    Error(err) -> err
    Ok(query) -> {
      let url =
        "https://html.duckduckgo.com/html/?q=" <> uri.percent_encode(query)
      case http_get(url) {
        Error(err) -> err
        Ok(body) ->
          case parse_duckduckgo_html(body) {
            [] -> "No search results found for: " <> query
            results ->
              results
              |> list.take(max_search_results)
              |> list.index_map(fn(item, idx) {
                let #(title, link, snippet) = item
                int.to_string(idx + 1)
                <> ". "
                <> title
                <> " ("
                <> link
                <> ")\n"
                <> snippet
              })
              |> string.join("\n\n")
              |> redact_secrets(cfg, _)
          }
      }
    }
  }
}

pub fn parse_duckduckgo_html(html: String) -> List(#(String, String, String)) {
  case string.split(html, "class=\"result__a\"") {
    [] | [_] -> []
    [_, ..blocks] -> list.filter_map(blocks, parse_ddg_block)
  }
}

fn parse_ddg_block(block: String) -> Result(#(String, String, String), Nil) {
  let href = case string.split_once(block, "href=\"") {
    Ok(#(_, after_href)) ->
      case string.split_once(after_href, "\"") {
        Ok(#(raw_href, _)) -> unwrap_ddg_url(decode_html_entities(raw_href))
        Error(_) -> ""
      }
    Error(_) -> ""
  }

  let title = case string.split_once(block, ">") {
    Ok(#(_, after_gt)) ->
      case string.split_once(after_gt, "</a>") {
        Ok(#(raw_title, _)) ->
          raw_title |> strip_html() |> normalize_whitespace()
        Error(_) -> ""
      }
    Error(_) -> ""
  }

  let snippet = case string.split_once(block, "class=\"result__snippet\"") {
    Ok(#(_, after_snip)) ->
      case string.split_once(after_snip, ">") {
        Ok(#(_, after_gt)) ->
          case string.split_once(after_gt, "</a>") {
            Ok(#(raw_snip, _)) ->
              raw_snip |> strip_html() |> normalize_whitespace()
            Error(_) ->
              case string.split_once(after_gt, "</div>") {
                Ok(#(raw_snip, _)) ->
                  raw_snip |> strip_html() |> normalize_whitespace()
                Error(_) -> ""
              }
          }
        Error(_) -> ""
      }
    Error(_) -> ""
  }

  case title, href {
    "", _ | _, "" -> Error(Nil)
    _, _ -> Ok(#(title, href, snippet))
  }
}

fn unwrap_ddg_url(raw: String) -> String {
  let normalized = case string.starts_with(raw, "//") {
    True -> "https:" <> raw
    False -> raw
  }

  case uri.parse(normalized) {
    Ok(parsed) ->
      case parsed.query {
        Some(q) ->
          case uri.parse_query(q) {
            Ok(params) ->
              list.key_find(params, "uddg")
              |> result.unwrap(normalized)
            Error(_) -> normalized
          }
        None -> normalized
      }
    Error(_) -> normalized
  }
}

pub fn strip_html(input: String) -> String {
  strip_html_loop(string.to_graphemes(input), False, [])
  |> string.concat()
  |> decode_html_entities()
}

fn strip_html_loop(
  chars: List(String),
  in_tag: Bool,
  acc: List(String),
) -> List(String) {
  case chars {
    [] -> list.reverse(acc)
    ["<", ..rest] -> strip_html_loop(rest, True, acc)
    [">", ..rest] if in_tag -> strip_html_loop(rest, False, [" ", ..acc])
    [_, ..rest] if in_tag -> strip_html_loop(rest, True, acc)
    [c, ..rest] -> strip_html_loop(rest, False, [c, ..acc])
  }
}

fn decode_html_entities(text: String) -> String {
  text
  |> string.replace(each: "&amp;", with: "&")
  |> string.replace(each: "&lt;", with: "<")
  |> string.replace(each: "&gt;", with: ">")
  |> string.replace(each: "&quot;", with: "\"")
  |> string.replace(each: "&#39;", with: "'")
  |> string.replace(each: "&#x27;", with: "'")
  |> string.replace(each: "&nbsp;", with: " ")
}

fn normalize_whitespace(text: String) -> String {
  text
  |> string.replace(each: "\r", with: " ")
  |> string.replace(each: "\n", with: " ")
  |> string.replace(each: "\t", with: " ")
  |> string.split(" ")
  |> list.filter(fn(s) { s != "" })
  |> string.join(" ")
}

fn truncate_text(text: String, max_chars: Int) -> String {
  case string.length(text) <= max_chars {
    True -> text
    False -> string.slice(text, 0, max_chars) <> "\n...[truncated]"
  }
}
