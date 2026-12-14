import glyde
import glyde/api
import glyde/message
import sqlight

pub type Command {
  Command(
    name: String,
    description: String,
    execute: fn(Config, glyde.Api, glyde.Message) ->
      Result(message.Message, api.CallFailure),
  )
}

pub type AiAPI {
  AiAPI(key: String, model: String, url: String, system_prompt: String)
}

pub type Config {
  Config(
    token: String,
    prefix: String,
    id: String,
    admin_ids: List(String),
    db: sqlight.Connection,
    ai: AiAPI,
  )
}
