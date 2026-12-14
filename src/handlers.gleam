import ai/openai
import ai/tools
import commands/registry
import db
import gleam/io
import gleam/list
import gleam/option.{Some}
import gleam/string
import glyde/api
import glyde/field
import glyde/id
import glyde/message
import helpers
import sqlight
import types

pub fn handle_msg(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  case msg.author.id == id.from_string(cfg.id) {
    True -> Nil
    False -> {
      let content = msg.content
      let mention = "<@" <> cfg.id <> ">"

      case string.starts_with(content, cfg.prefix) {
        True -> handle_command(client, msg, cfg)
        False ->
          case string.contains(content, mention) {
            True -> handle_mention(client, msg, cfg)
            False -> handle_reply(client, msg, cfg)
          }
      }
    }
  }
}

pub fn handle_command(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  let raw = string.drop_start(msg.content, string.length(cfg.prefix))
  let name = case string.split_once(raw, " ") {
    Ok(#(cmd_name, _args)) -> cmd_name
    Error(_) -> raw
  }

  case list.find(registry.all(), fn(cmd) { cmd.name == name }) {
    Ok(cmd) -> {
      case cmd.execute(cfg, client, msg) {
        Ok(_) -> {
          io.println("Command executed: " <> name)
          Nil
        }

        Error(error) -> {
          let description = api.describe_failure(error)

          let _ =
            helpers.msg_sanitized("Error: " <> description, client, msg, cfg)

          io.println_error(description)
          Nil
        }
      }
    }

    Error(_) -> {
      io.println("Unknown command: " <> name)
      Nil
    }
  }
}

pub fn handle_reply(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  let is_reply_to_bot = case msg.referenced_message {
    field.Present(ref) -> ref.author.id == id.from_string(cfg.id)
    field.Null | field.Absent -> False
  }

  case is_reply_to_bot {
    True -> reply_with_ai(client, msg, cfg)
    False -> Nil
  }
}

pub fn handle_mention(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  reply_with_ai(client, msg, cfg)
}

const history_limit = 20

const channel_context_limit = 10

pub fn format_channel_messages(
  messages: List(message.Message),
) -> List(String) {
  messages
  |> list.reverse()
  |> list.filter_map(fn(m) {
    let content = string.trim(m.content)
    case content {
      "" -> Error(Nil)
      _ -> {
        let author = case m.author.global_name, m.author.username {
          Some(name), _ if name != "" -> name
          _, username if username != "" -> username
          _, _ -> "unknown"
        }
        Ok(
          "["
          <> "id:"
          <> id.to_string(m.id)
          <> "] "
          <> author
          <> ": "
          <> content,
        )
      }
    }
  })
}

fn load_channel_context(client: api.Api, msg: message.Message) -> List(String) {
  case
    message.list(
      client,
      msg.channel_id,
      cursor: Some(message.Before(msg.id)),
      limit: Some(channel_context_limit),
    )
  {
    Ok(messages) -> format_channel_messages(messages)
    Error(err) -> {
      io.println_error(
        "Failed to load channel context: " <> api.describe_failure(err),
      )
      []
    }
  }
}

fn load_history(
  conn: sqlight.Connection,
  channel_id: String,
) -> List(db.ChatMessage) {
  case db.get_recent_messages(conn, channel_id, history_limit) {
    Ok(messages) -> messages
    Error(err) -> {
      io.println_error("Failed to load chat history: " <> string.inspect(err))
      []
    }
  }
}

fn save_role_message(
  conn: sqlight.Connection,
  channel_id: String,
  role: String,
  content: String,
) -> Nil {
  case db.save_message(conn, channel_id, role, content) {
    Ok(_) -> Nil
    Error(err) -> {
      io.println_error(
        "Failed to save " <> role <> " message: " <> string.inspect(err),
      )
      Nil
    }
  }
}

fn save_exchange(
  conn: sqlight.Connection,
  channel_id: String,
  prompt: String,
  reply: String,
  token: String,
) -> Nil {
  case token != "" && string.contains(reply, token) {
    True -> Nil
    False -> {
      save_role_message(conn, channel_id, "user", prompt)
      save_role_message(conn, channel_id, "assistant", reply)
    }
  }
}

fn reply_with_ai(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  let mention = "<@" <> cfg.id <> ">"
  let prompt =
    msg.content
    |> string.replace(each: mention, with: "")
    |> string.trim()

  case prompt {
    "" -> Nil

    _ -> {
      let channel_id = id.to_string(msg.channel_id)
      let channel_context = load_channel_context(client, msg)
      let messages =
        load_history(cfg.db, channel_id)
        |> list.append([db.ChatMessage(role: "user", content: prompt)])
      let ctx = tools.ToolContext(cfg:, client:, msg:)

      case
        openai.chat_with_tools(
          cfg.ai,
          messages,
          channel_context,
          tools.definitions(),
          fn(call) { tools.execute(ctx, call) },
        )
      {
        Ok(reply) -> {
          case helpers.msg_sanitized(reply, client, msg, cfg) {
            Ok(_) -> save_exchange(cfg.db, channel_id, prompt, reply, cfg.token)
            Error(error) -> {
              io.println_error(
                "Failed to send AI reply: " <> api.describe_failure(error),
              )
              Nil
            }
          }
        }

        Error(err) -> {
          io.println_error("AI Error: " <> err)
          let _ =
            helpers.msg_sanitized(
              "Sorry, I couldn't process that right now (" <> err <> ").",
              client,
              msg,
              cfg,
            )
          Nil
        }
      }
    }
  }
}
