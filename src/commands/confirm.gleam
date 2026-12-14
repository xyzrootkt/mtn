import ai/tools
import db
import gleam/io
import gleam/option.{None, Some}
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

  case db.get_latest_pending_action(cfg.db, channel_id, user_id) {
    Error(err) -> {
      io.println_error("Failed to load pending action: " <> string.inspect(err))
      helpers.msg_sanitized("Failed to check pending actions.", api, msg, cfg)
    }

    Ok(None) ->
      helpers.msg_sanitized("No pending action to confirm.", api, msg, cfg)

    Ok(Some(action)) -> {
      let outcome = tools.execute_confirmed_action(cfg, api, action)
      let _ = db.delete_pending_action(cfg.db, action.id)

      case outcome {
        Ok(reply) -> helpers.msg_sanitized(reply, api, msg, cfg)
        Error(err) -> helpers.msg_sanitized(err, api, msg, cfg)
      }
    }
  }
}

pub fn command() -> types.Command {
  types.Command(
    name: "confirm",
    description: "Confirms a pending AI moderation/channel action",
    execute: execute,
  )
}
