local pkg = require("@zune/package")

return {
    name = "luau-sqlite3",
    version = "0.0.0",
    build = function(b: pkg.Build)
        if not b.findSystemLibrary("sqlite3") then
            -- TODO: attempt prebuilt download
            -- TODO: compile fallback
            error("sqlite3 not found, install it with your system package manager", 0)
        end

        b.bind({
            luau = {
                aliases = {
                    zune = b.std(),
                    sqlite = b.self():path("src"),
                },
            },
        })
    end,
    paths = { "src", "README.md", "LICENSE", "SQLITE-LICENSE" },
}
