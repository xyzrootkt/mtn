import config
import gleam/erlang/process
import gleam/io
import glyde
import glyde/intents
import handlers

pub fn main() -> Nil {
  case config.get() {
    Ok(cfg) -> {
      let bot =
        glyde.new(
          token: cfg.token,
          intents: intents.new([
            intents.Guilds,
            intents.GuildMessages,
            intents.MessageContent,
          ]),
        )
        |> glyde.on_ready(fn(_api, ready) {
          io.println("Logged in as: " <> ready.me.user.username)
        })
        |> glyde.on_message(fn(api, msg) { handlers.handle_msg(api, msg, cfg) })

      let assert Ok(_) = glyde.start(bot)
      process.sleep_forever()
    }

    Error(_) -> {
      io.println_error("Error: Check your .env configuration!")
    }
  }
}
