import glyde
import glyde/api
import glyde/message

pub type Command {
  Command(
    name: String,
    description: String,
    execute: fn(Config, glyde.Api, glyde.Message) ->
      Result(message.Message, api.CallFailure),
  )
}

pub type AiAPI {
  AiAPI(key: String, model: String, url: String)
}

pub type Config {
  Config(token: String, prefix: String, ai: AiAPI)
}
