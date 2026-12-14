import db
import gleam/io
import gleam/string
import glyde
import glyde/api as gapi
import glyde/id
import glyde/message
import helpers
import types

pub fn execute(
  cfg: types.Config,
  api: glyde.Api,
  msg: glyde.Message,
) -> Result(message.Message, gapi.CallFailure) {
  let channel_id = id.to_string(msg.channel_id)

  case db.clear_history(cfg.db, channel_id) {
    Ok(_) ->
      helpers.msg_sanitized(
        "Chat history cleared for this channel.",
        api,
        msg,
        cfg,
      )
    Error(err) -> {
      io.println_error("Failed to clear chat history: " <> string.inspect(err))
      helpers.msg_sanitized("Failed to clear chat history.", api, msg, cfg)
    }
  }
}

pub fn command() -> types.Command {
  types.Command(
    name: "clear",
    description: "Clears AI chat history for this channel",
    execute: execute,
  )
}
