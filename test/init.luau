--!strict

local fs = require("@zune/fs")
local task = zune.task
local testing = require("@zune/testing")
local sqlite = require("@self/../src")

local expect = testing.expect
local test = testing.test

local database_path = "test/sqlite-test.db"

test("memory", function()
    for _, path in { nil, ":memory:", ":MEMORY:" } :: { string? } do
        if path == ":MEMORY:" and fs.stat(path).kind ~= "none" then
            fs.deleteFile(path)
        end

        local database = sqlite.open(path)
        database:close()
    end

    expect(fs.stat(":MEMORY:").kind).toBe("none")
end)

test("file", function()
    if fs.stat(database_path).kind ~= "none" then
        fs.deleteFile(database_path)
    end

    local database = sqlite.open(database_path)
    database:close()
    expect(fs.stat(database_path).kind).toBe("file")
    fs.deleteFile(database_path)
end)

test("query", function()
    local database = sqlite.open()
    expect(database:exec("CREATE TABLE users(id TEXT PRIMARY KEY, age FLOAT)")).toBe(expect.similar({
        last_insert_row_id = 0,
        changes = 0,
    }))

    local insert = database:query(buffer.fromstring("INSERT INTO users VALUES (:id, :age)"))
    expect(insert:run({ [":id"] = "a", [":age"] = 25 })).toBe(expect.similar({
        last_insert_row_id = 1,
        changes = 1,
    }))
    insert:run({ [":id"] = "b", [":age"] = 27 })
    insert:run({ [":id"] = "c" })

    local select = database:query("SELECT id, age FROM users ORDER BY id")
    expect(select:get()).toBe(expect.similar({ id = "a", age = 25 }))
    expect(select:all({})).toBe(expect.similar({
        { id = "a", age = 25 },
        { id = "b", age = 27 },
        { id = "c" },
    }))
    expect(database:query("SELECT count(*) AS count FROM users"):get()).toBe(expect.similar({ count = 3 }))

    database:close()
end)

test("transaction", function()
    local database = sqlite.open()
    database:exec("CREATE TABLE users(id TEXT PRIMARY KEY)")
    local insert = database:query("INSERT INTO users VALUES (:id)")
    local select = database:query("SELECT id FROM users ORDER BY id")

    local commit = database:transaction(function(values: { string }): { string }
        for _, value in values do
            task.wait(0.001)
            insert:run({ [":id"] = value })
        end
        return values
    end, "immediate")

    local values = { "a", "b" }
    expect(commit(values)).toBe(values)
    expect(select:all()).toBe(expect.similar({ { id = "a" }, { id = "b" } }))

    local rollback = database:transaction(function()
        insert:run({ [":id"] = "c" })
        error("stop")
    end)
    expect(rollback).toThrow("stop")
    expect(select:all()).toBe(expect.similar({ { id = "a" }, { id = "b" } }))

    database:close()
end)

test("binary", function()
    local database = sqlite.open()
    database:exec("CREATE TABLE payloads(text_value TEXT, binary_value BLOB)")
    database:exec("INSERT INTO payloads VALUES (:text, :binary)", {
        text = "x\0y",
        binary = buffer.fromstring("a\0b"),
    })

    local row = database:query("SELECT text_value, binary_value FROM payloads"):get()
    expect(row).toBe(expect.type("table"))
    if row then
        expect(row.text_value).toBe("x\0y")
        expect(buffer.tostring(row.binary_value :: buffer)).toBe("a\0b")
    end

    database:close()
end)

test("bigint", function()
    local database = sqlite.open()
    database:exec("CREATE TABLE values_table(value INTEGER)")
    database:exec("INSERT INTO values_table VALUES (9223372036854775807)")

    local value = database:query("SELECT value FROM values_table"):get() :: sqlite.SQLite3Values
    local integer = value.value :: sqlite.SQLite3BigInteger
    expect(integer.kind).toBe("bigint")
    expect(typeof(integer.value)).toBe("buffer")
    expect(buffer.len(integer.value)).toBe(8)

    database:exec("INSERT INTO values_table VALUES (:value)", { value = integer })
    local bigint_result = database:query("SELECT count(*) AS count FROM values_table"):get()
    expect(bigint_result).toBe(expect.similar({ count = 2 }))

    database:close()
end)

test("lifecycle", function()
    local database = sqlite.open()
    database:exec("CREATE TABLE values_table(value INTEGER UNIQUE)")
    local insert = database:query("INSERT INTO values_table VALUES (:value)")

    insert:run({ value = 1 })
    expect(function()
        insert:run({ value = 1 })
    end).toThrow("SQLite step failed (19): UNIQUE constraint failed: values_table.value")
    insert:run({ value = 2 })

    local empty = database:query("SELECT 1 AS value WHERE 0")
    expect(empty:get()).toBeNil()
    empty:finalize()
    empty:finalize()
    insert:finalize()
    database:close()
    database:close()
end)
