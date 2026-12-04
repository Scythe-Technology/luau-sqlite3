--!strict

local c = zune.c
local ascii = zune.ascii
local mem = zune.mem

export type TransactionKind = "deferred" | "immediate" | "exclusive"
export type SQLite3BigInteger = {
    kind: "bigint",
    value: buffer,
}
export type SQLite3Value = number | string | buffer | SQLite3BigInteger
export type SQLite3Values = { [string]: SQLite3Value }
export type SQLite3Arguments = { [string]: any }
export type SQLite3Result = {
    last_insert_row_id: number | SQLite3BigInteger,
    changes: number,
}

local Database = {} :: DatabaseImpl
Database.__index = Database

local Statement = {} :: StatementImpl
Statement.__index = Statement

type DatabaseImpl = {
    __index: DatabaseImpl,
    transaction: (
        self: SQLite3Database,
        callback: (...any) -> ...any,
        kind: TransactionKind?
    ) -> (...any) -> ...any,
    query: (self: SQLite3Database, query: string | buffer) -> SQLite3Statement,
    exec: (self: SQLite3Database, query: string | buffer, args: SQLite3Arguments?) -> SQLite3Result,
    close: (self: SQLite3Database) -> (),
}
export type SQLite3Database = setmetatable<{ handle: CPointer? }, DatabaseImpl>

type StatementImpl = {
    __index: StatementImpl,
    run: (self: SQLite3Statement, args: SQLite3Arguments?) -> SQLite3Result,
    get: (self: SQLite3Statement, args: SQLite3Arguments?) -> SQLite3Values?,
    all: (self: SQLite3Statement, args: SQLite3Arguments?) -> { SQLite3Values },
    finalize: (self: SQLite3Statement) -> (),
}
export type SQLite3Statement = setmetatable<{
    database: SQLite3Database,
    handle: CPointer?,
}, StatementImpl>

local SQLITE_OK = 0
local SQLITE_INTEGER = 1
local SQLITE_FLOAT = 2
local SQLITE_TEXT = 3
local SQLITE_BLOB = 4
local SQLITE_NULL = 5
local SQLITE_ROW = 100
local SQLITE_DONE = 101
local MIN_SAFE_INTEGER = -9007199254740992
local MAX_SAFE_INTEGER = 9007199254740991

local library_path = `{c.prefix}sqlite3.{c.suffix}`

local sqlite = c.dlopen(library_path)

local function bind(name: string, returns: AnyCType, args: { AnyCType }): (...any) -> any
    local symbol = sqlite:getSymbol(name)
    if symbol == nil then
        error(`SQLite symbol "{name}" is missing from {library_path}`, 0)
    end
    return c.fn(returns, args, symbol)
end

local pointer = c.types.pointer
local int = c.types.int32

local sqlite3_open = bind("sqlite3_open", int, { pointer, pointer })
local sqlite3_close_v2 = bind("sqlite3_close_v2", int, { pointer })
local sqlite3_errmsg = bind("sqlite3_errmsg", pointer, { pointer })
local sqlite3_prepare_v2 = bind("sqlite3_prepare_v2", int, { pointer, pointer, int, pointer, pointer })
local sqlite3_step = bind("sqlite3_step", int, { pointer })
local sqlite3_reset = bind("sqlite3_reset", int, { pointer })
local sqlite3_clear_bindings = bind("sqlite3_clear_bindings", int, { pointer })
local sqlite3_finalize = bind("sqlite3_finalize", int, { pointer })
local sqlite3_bind_parameter_index = bind("sqlite3_bind_parameter_index", int, { pointer, pointer })
local sqlite3_bind_int64 = bind("sqlite3_bind_int64", int, { pointer, int, c.types.int64 })
local sqlite3_bind_double = bind("sqlite3_bind_double", int, { pointer, int, c.types.double })
local sqlite3_bind_text = bind("sqlite3_bind_text", int, { pointer, int, pointer, int, pointer })
local sqlite3_bind_blob = bind("sqlite3_bind_blob", int, { pointer, int, pointer, int, pointer })
local sqlite3_column_count = bind("sqlite3_column_count", int, { pointer })
local sqlite3_column_name = bind("sqlite3_column_name", pointer, { pointer, int })
local sqlite3_column_type = bind("sqlite3_column_type", int, { pointer, int })
local sqlite3_column_int64 = bind("sqlite3_column_int64", c.types.int64, { pointer, int })
local sqlite3_column_double = bind("sqlite3_column_double", c.types.double, { pointer, int })
local sqlite3_column_text = bind("sqlite3_column_text", pointer, { pointer, int })
local sqlite3_column_blob = bind("sqlite3_column_blob", pointer, { pointer, int })
local sqlite3_column_bytes = bind("sqlite3_column_bytes", int, { pointer, int })
local sqlite3_last_insert_rowid = bind("sqlite3_last_insert_rowid", c.types.int64, { pointer })
local sqlite3_changes = bind("sqlite3_changes", int, { pointer })

local transient_address = buffer.create(pointer:size())
for i = 0, buffer.len(transient_address) - 1 do
    buffer.writeu8(transient_address, i, 255)
end
local sqlite_transient = c.ptrFromAddress(transient_address)

local function readInteger(value: buffer): number | SQLite3BigInteger
    local ok, res = pcall(mem.readi64, value, 0)
    if ok then
        return res
    end

    local bits = buffer.create(8)
    mem.copy(bits, 0, value, 0, 8)
    return {
        kind = "bigint",
        value = bits,
    }
end

local function databaseError(database: SQLite3Database, prefix: string?): string
    local handle = database.handle
    if handle == nil then
        return prefix or "database is closed"
    end

    local message_span = sqlite3_errmsg(handle):span()
    local message = buffer.tostring(mem.slice(message_span, 0, buffer.len(message_span) - 1))
    if prefix == nil or prefix == "" then
        return message
    end
    return `{prefix}: {message}`
end

local function requireDatabase(database: SQLite3Database): CPointer
    local handle = database.handle
    if handle == nil then
        error("SQLite database is closed", 2)
    end
    return handle
end

local function requireStatement(statement: SQLite3Statement): CPointer
    requireDatabase(statement.database)
    local handle = statement.handle
    if handle == nil then
        error("SQLite statement is finalized", 2)
    end
    return handle
end

local function checkResult(code: number, database: SQLite3Database, operation: string)
    if code ~= SQLITE_OK then
        error(databaseError(database, `{operation} failed`), 2)
    end
end

local function bindIndex(statement: CPointer, key: string): number
    local index: number = sqlite3_bind_parameter_index(statement, key)
    if index ~= 0 then
        return index
    end

    for _, prefix in { ":", "@", "$" } do
        index = sqlite3_bind_parameter_index(statement, `{prefix}{key}`)
        if index ~= 0 then
            return index
        end
    end

    error(`SQLite statement has no parameter named "{key}"`, 3)
end

local function bindValue(statement: CPointer, index: number, value: any)
    if type(value) == "number" then
        if value >= MIN_SAFE_INTEGER and value <= MAX_SAFE_INTEGER and value % 1 == 0 then
            local bytes = buffer.create(8)
            mem.writei64(bytes, 0, value)
            return sqlite3_bind_int64(statement, index, bytes)
        end
        return sqlite3_bind_double(statement, index, value)
    elseif type(value) == "string" then
        return sqlite3_bind_text(statement, index, buffer.fromstring(value), #value, sqlite_transient)
    elseif typeof(value) == "buffer" then
        return sqlite3_bind_blob(statement, index, value, buffer.len(value), sqlite_transient)
    elseif type(value) == "table" and value.kind == "bigint" and typeof(value.value) == "buffer" then
        if buffer.len(value.value) ~= 8 then
            error("SQLite bigint must contain an 8-byte buffer", 3)
        end
        return sqlite3_bind_int64(statement, index, value.value)
    end

    error(`unsupported SQLite value type "{typeof(value)}"`, 3)
end

local function bindValues(statement: SQLite3Statement, args: SQLite3Arguments?)
    local handle = requireStatement(statement)
    sqlite3_reset(handle)
    checkResult(sqlite3_clear_bindings(handle), statement.database, "clearing bindings")

    if args == nil then
        return
    end

    for key, value in args do
        local index = bindIndex(handle, key)
        checkResult(bindValue(handle, index, value), statement.database, `binding "{key}"`)
    end
end

local function rowValue(statement: CPointer, column: number): SQLite3Value?
    local column_type: number = sqlite3_column_type(statement, column)
    if column_type == SQLITE_NULL then
        return nil
    elseif column_type == SQLITE_INTEGER then
        return readInteger(sqlite3_column_int64(statement, column))
    elseif column_type == SQLITE_FLOAT then
        return sqlite3_column_double(statement, column)
    elseif column_type == SQLITE_TEXT or column_type == SQLITE_BLOB then
        local length: number = sqlite3_column_bytes(statement, column)
        local bytes = buffer.create(length)
        if length > 0 then
            local data: CPointer = if column_type == SQLITE_TEXT
                then sqlite3_column_text(statement, column)
                else sqlite3_column_blob(statement, column)
            data:read(0, bytes, 0, length)
        end
        if column_type == SQLITE_TEXT then
            return buffer.tostring(bytes)
        end
        return bytes
    end

    error(`unknown SQLite column type "{column_type}"`, 3)
end

local function readRow(statement: CPointer): SQLite3Values
    local row: SQLite3Values = {}
    local count: number = sqlite3_column_count(statement)
    for column = 0, count - 1 do
        local name_span = sqlite3_column_name(statement, column):span()
        local name = buffer.tostring(mem.slice(name_span, 0, buffer.len(name_span) - 1))
        local value = rowValue(statement, column)
        if value ~= nil then
            row[name] = value
        end
    end
    return row
end

local function stepError(statement: SQLite3Statement, code: number): never
    error(databaseError(statement.database, `SQLite step failed ({code})`), 3)
end

local function statementResult(statement: SQLite3Statement): SQLite3Result
    local database = requireDatabase(statement.database)
    return {
        last_insert_row_id = readInteger(sqlite3_last_insert_rowid(database)),
        changes = sqlite3_changes(database),
    }
end

function Statement.run(self: SQLite3Statement, args: SQLite3Arguments?): SQLite3Result
    bindValues(self, args)
    local handle = requireStatement(self)

    while true do
        local code: number = sqlite3_step(handle)
        if code == SQLITE_DONE then
            return statementResult(self)
        elseif code ~= SQLITE_ROW then
            stepError(self, code)
        end
    end
end

function Statement.get(self: SQLite3Statement, args: SQLite3Arguments?): SQLite3Values?
    bindValues(self, args)
    local handle = requireStatement(self)
    local code: number = sqlite3_step(handle)

    if code == SQLITE_ROW then
        local row = readRow(handle)
        checkResult(sqlite3_reset(handle), self.database, "reset")
        return row
    elseif code == SQLITE_DONE then
        checkResult(sqlite3_reset(handle), self.database, "reset")
        return nil
    end

    return stepError(self, code)
end

function Statement.all(self: SQLite3Statement, args: SQLite3Arguments?): { SQLite3Values }
    bindValues(self, args)
    local handle = requireStatement(self)
    local rows: { SQLite3Values } = {}

    while true do
        local code: number = sqlite3_step(handle)
        if code == SQLITE_ROW then
            table.insert(rows, readRow(handle))
        elseif code == SQLITE_DONE then
            checkResult(sqlite3_reset(handle), self.database, "reset")
            return rows
        else
            stepError(self, code)
        end
    end
end

function Statement.finalize(self: SQLite3Statement)
    local handle = self.handle
    if handle == nil then
        return
    end

    self.handle = nil
    sqlite3_finalize(handle)
end

function Database.query(self: SQLite3Database, query: string | buffer): SQLite3Statement
    local db_handle = requireDatabase(self)
    local statement_out = c.alloc(pointer:size())
    local length = if type(query) == "string" then #query else buffer.len(query)
    local res: number = sqlite3_prepare_v2(db_handle, query, length, statement_out, c.null())
    local handle: CPointer = statement_out:readptr()
    c.free(statement_out)

    if res ~= SQLITE_OK then
        error(databaseError(self, "preparing statement failed"), 2)
    end
    if handle:tag() == nil then
        error("query did not contain a statement", 2)
    end

    return setmetatable({
        database = self,
        handle = handle,
    }, Statement)
end

function Database.exec(self: SQLite3Database, query: string | buffer, args: SQLite3Arguments?): SQLite3Result
    local statement = self:query(query)
    local ok, res: any = pcall(statement.run, statement, args)
    statement:finalize()
    if not ok then
        error(res, 0)
    end
    return res
end

function Database.close(self: SQLite3Database)
    local handle = self.handle
    if handle == nil then
        return
    end

    local res: number = sqlite3_close_v2(handle)
    if res ~= SQLITE_OK then
        error(databaseError(self, "closing database failed"), 2)
    end
    self.handle = nil
end

function Database.transaction(
    self: SQLite3Database,
    callback: (...any) -> ...any,
    kind: TransactionKind?
): (...any) -> ...any
    local transaction_kind = kind or "deferred"
    if transaction_kind ~= "deferred" and transaction_kind ~= "immediate" and transaction_kind ~= "exclusive" then
        error(`invalid transaction kind "{transaction_kind}"`, 2)
    end

    return function(...: any): ...any
        self:exec(`BEGIN {string.upper(transaction_kind)}`)
        local res = table.pack(pcall(callback, ...))
        if not res[1] then
            local rollback_ok, rollback_error = pcall(self.exec, self, "ROLLBACK", nil)
            if not rollback_ok then
                error(`{res[2]}; rollback failed: {rollback_error}`, 0)
            end
            error(res[2], 0)
        end

        self:exec("COMMIT")
        return table.unpack(res, 2, res.n)
    end
end

local function open(path: string?): SQLite3Database
    local db_path = path or ":memory:"
    if ascii.eqlIgnoreCase(db_path, ":memory:") then
        db_path = ":memory:"
    end

    local db_out = c.alloc(pointer:size())
    local res: number = sqlite3_open(db_path, db_out)
    local db_handle: CPointer = db_out:readptr()
    c.free(db_out)

    local database: SQLite3Database = setmetatable({
        handle = db_handle,
    }, Database)

    if res ~= SQLITE_OK then
        local message = databaseError(database, "opening database failed")
        sqlite3_close_v2(db_handle)
        database.handle = nil
        error(message, 2)
    end
    return database
end

return {
    open = open,
}
