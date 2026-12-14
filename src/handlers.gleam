import commands/registry
import gleam/io
import gleam/list
import gleam/string
import glyde/api
import glyde/message
import helpers
import types

pub fn handle_msg(
  client: api.Api,
  msg: message.Message,
  cfg: types.Config,
) -> Nil {
  let content = msg.content

  case string.starts_with(content, cfg.prefix) {
    False -> Nil

    True -> {
      let name = string.drop_start(content, string.length(cfg.prefix))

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
  }
}
