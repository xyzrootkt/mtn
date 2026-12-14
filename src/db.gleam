import gleam/dynamic/decode
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import sqlight

pub type ChatMessage {
  ChatMessage(role: String, content: String)
}

pub type Note {
  Note(key: String, content: String, updated_at: Int)
}

pub type PendingAction {
  PendingAction(
    id: Int,
    channel_id: String,
    user_id: String,
    action_type: String,
    payload: String,
    description: String,
  )
}

/// Opens a persistent connection (or call `with_db` per query if sharing across processes)
pub fn connect(path: String) -> Result(sqlight.Connection, sqlight.Error) {
  use conn <- result.try(sqlight.open(path))
  // Enable WAL mode and foreign keys for better concurrency and safety
  use _ <- result.try(sqlight.exec(
    "PRAGMA journal_mode = WAL;
     PRAGMA synchronous = NORMAL;
     PRAGMA busy_timeout = 5000;",
    conn,
  ))
  use _ <- result.try(migrate(conn))
  Ok(conn)
}

fn migrate(conn: sqlight.Connection) -> Result(Nil, sqlight.Error) {
  sqlight.exec(
    "CREATE TABLE IF NOT EXISTS chat_history (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       channel_id TEXT NOT NULL,
       role TEXT NOT NULL,
       content TEXT NOT NULL,
       created_at INTEGER DEFAULT (unixepoch())
     );
     CREATE INDEX IF NOT EXISTS idx_chat_channel
       ON chat_history(channel_id, id DESC);
     CREATE TABLE IF NOT EXISTS notes (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       channel_id TEXT NOT NULL,
       key TEXT NOT NULL,
       content TEXT NOT NULL,
       updated_at INTEGER DEFAULT (unixepoch()),
       UNIQUE(channel_id, key)
     );
     CREATE INDEX IF NOT EXISTS idx_notes_channel
       ON notes(channel_id, updated_at DESC);
     CREATE TABLE IF NOT EXISTS pending_actions (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       channel_id TEXT NOT NULL,
       user_id TEXT NOT NULL,
       action_type TEXT NOT NULL,
       payload TEXT NOT NULL,
       description TEXT NOT NULL,
       created_at INTEGER DEFAULT (unixepoch())
     );
     CREATE INDEX IF NOT EXISTS idx_pending_channel_user
       ON pending_actions(channel_id, user_id, id DESC);",
    conn,
  )
}

pub fn save_message(
  conn: sqlight.Connection,
  channel_id: String,
  role: String,
  content: String,
) -> Result(Nil, sqlight.Error) {
  let sql =
    "INSERT INTO chat_history (channel_id, role, content) VALUES (?, ?, ?)"

  sqlight.query(
    sql,
    on: conn,
    with: [sqlight.text(channel_id), sqlight.text(role), sqlight.text(content)],
    expecting: decode.dynamic,
  )
  |> result.replace(Nil)
}

pub fn get_recent_messages(
  conn: sqlight.Connection,
  channel_id: String,
  limit: Int,
) -> Result(List(ChatMessage), sqlight.Error) {
  let decoder = {
    use role <- decode.field(0, decode.string)
    use content <- decode.field(1, decode.string)
    decode.success(ChatMessage(role:, content:))
  }

  let sql =
    "SELECT role, content FROM chat_history
     WHERE channel_id = ?
     ORDER BY id DESC
     LIMIT ?"

  use rows <- result.try(sqlight.query(
    sql,
    on: conn,
    with: [sqlight.text(channel_id), sqlight.int(limit)],
    expecting: decoder,
  ))

  // Reverse so messages are in chronological order (oldest -> newest)
  Ok(list.reverse(rows))
}

pub fn clear_history(
  conn: sqlight.Connection,
  channel_id: String,
) -> Result(Nil, sqlight.Error) {
  sqlight.query(
    "DELETE FROM chat_history WHERE channel_id = ?",
    on: conn,
    with: [sqlight.text(channel_id)],
    expecting: decode.dynamic,
  )
  |> result.replace(Nil)
}

pub fn save_note(
  conn: sqlight.Connection,
  channel_id: String,
  key: String,
  content: String,
) -> Result(Nil, sqlight.Error) {
  let sql =
    "INSERT INTO notes (channel_id, key, content, updated_at)
     VALUES (?, ?, ?, unixepoch())
     ON CONFLICT(channel_id, key) DO UPDATE SET
       content = excluded.content,
       updated_at = unixepoch()"

  sqlight.query(
    sql,
    on: conn,
    with: [sqlight.text(channel_id), sqlight.text(key), sqlight.text(content)],
    expecting: decode.dynamic,
  )
  |> result.replace(Nil)
}

fn escape_like(input: String) -> String {
  input
  |> string.replace(each: "\\", with: "\\\\")
  |> string.replace(each: "%", with: "\\%")
  |> string.replace(each: "_", with: "\\_")
}

pub fn get_notes(
  conn: sqlight.Connection,
  channel_id: String,
  query: String,
  limit: Int,
) -> Result(List(Note), sqlight.Error) {
  let decoder = {
    use key <- decode.field(0, decode.string)
    use content <- decode.field(1, decode.string)
    use updated_at <- decode.field(2, decode.int)
    decode.success(Note(key:, content:, updated_at:))
  }

  case string.trim(query) {
    "" ->
      sqlight.query(
        "SELECT key, content, updated_at FROM notes
         WHERE channel_id = ?
         ORDER BY updated_at DESC, id DESC
         LIMIT ?",
        on: conn,
        with: [sqlight.text(channel_id), sqlight.int(limit)],
        expecting: decoder,
      )
    trimmed -> {
      let pattern = "%" <> escape_like(trimmed) <> "%"
      sqlight.query(
        "SELECT key, content, updated_at FROM notes
         WHERE channel_id = ?
           AND (key LIKE ? ESCAPE '\\' OR content LIKE ? ESCAPE '\\')
         ORDER BY updated_at DESC, id DESC
         LIMIT ?",
        on: conn,
        with: [
          sqlight.text(channel_id),
          sqlight.text(pattern),
          sqlight.text(pattern),
          sqlight.int(limit),
        ],
        expecting: decoder,
      )
    }
  }
}

pub fn delete_note(
  conn: sqlight.Connection,
  channel_id: String,
  key: String,
) -> Result(Bool, sqlight.Error) {
  use rows <- result.try(sqlight.query(
    "DELETE FROM notes WHERE channel_id = ? AND key = ? RETURNING id",
    on: conn,
    with: [sqlight.text(channel_id), sqlight.text(key)],
    expecting: decode.at([0], decode.int),
  ))
  Ok(rows != [])
}

pub fn create_pending_action(
  conn: sqlight.Connection,
  channel_id: String,
  user_id: String,
  action_type: String,
  payload: String,
  description: String,
) -> Result(Int, sqlight.Error) {
  use rows <- result.try(sqlight.query(
    "INSERT INTO pending_actions (channel_id, user_id, action_type, payload, description)
     VALUES (?, ?, ?, ?, ?)
     RETURNING id",
    on: conn,
    with: [
      sqlight.text(channel_id),
      sqlight.text(user_id),
      sqlight.text(action_type),
      sqlight.text(payload),
      sqlight.text(description),
    ],
    expecting: decode.at([0], decode.int),
  ))

  case rows {
    [id, ..] -> Ok(id)
    [] ->
      Error(sqlight.SqlightError(
        code: sqlight.GenericError,
        message: "Insert did not return id",
        offset: -1,
      ))
  }
}

pub fn get_latest_pending_action(
  conn: sqlight.Connection,
  channel_id: String,
  user_id: String,
) -> Result(Option(PendingAction), sqlight.Error) {
  let decoder = {
    use id <- decode.field(0, decode.int)
    use channel <- decode.field(1, decode.string)
    use user <- decode.field(2, decode.string)
    use action_type <- decode.field(3, decode.string)
    use payload <- decode.field(4, decode.string)
    use description <- decode.field(5, decode.string)
    decode.success(PendingAction(
      id:,
      channel_id: channel,
      user_id: user,
      action_type:,
      payload:,
      description:,
    ))
  }

  use rows <- result.try(sqlight.query(
    "SELECT id, channel_id, user_id, action_type, payload, description
     FROM pending_actions
     WHERE channel_id = ? AND user_id = ? AND created_at >= unixepoch() - 300
     ORDER BY id DESC
     LIMIT 1",
    on: conn,
    with: [sqlight.text(channel_id), sqlight.text(user_id)],
    expecting: decoder,
  ))

  case rows {
    [action, ..] -> Ok(Some(action))
    [] -> Ok(None)
  }
}

pub fn delete_pending_action(
  conn: sqlight.Connection,
  id: Int,
) -> Result(Nil, sqlight.Error) {
  sqlight.query(
    "DELETE FROM pending_actions WHERE id = ?",
    on: conn,
    with: [sqlight.int(id)],
    expecting: decode.dynamic,
  )
  |> result.replace(Nil)
}

pub fn clear_pending_actions(
  conn: sqlight.Connection,
  channel_id: String,
  user_id: String,
) -> Result(Int, sqlight.Error) {
  use rows <- result.try(sqlight.query(
    "DELETE FROM pending_actions WHERE channel_id = ? AND user_id = ? RETURNING id",
    on: conn,
    with: [sqlight.text(channel_id), sqlight.text(user_id)],
    expecting: decode.at([0], decode.int),
  ))
  Ok(list.length(rows))
}
