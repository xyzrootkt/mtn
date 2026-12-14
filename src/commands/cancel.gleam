import db
import gleam/int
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
  let user_id = id.to_string(msg.author.id)

  case db.clear_pending_actions(cfg.db, channel_id, user_id) {
    Error(err) -> {
      io.println_error(
        "Failed to cancel pending actions: " <> string.inspect(err),
      )
      helpers.msg_sanitized("Failed to cancel pending actions.", api, msg, cfg)
    }

    Ok(0) ->
      helpers.msg_sanitized("No pending action to cancel.", api, msg, cfg)

    Ok(count) ->
      helpers.msg_sanitized(
        "Cancelled " <> int.to_string(count) <> " pending action(s).",
        api,
        msg,
        cfg,
      )
  }
}

pub fn command() -> types.Command {
  types.Command(
    name: "cancel",
    description: "Cancels pending AI moderation/channel actions",
    execute: execute,
  )
}
