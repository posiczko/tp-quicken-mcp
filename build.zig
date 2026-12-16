const std = @import("std");

// The server advertises `server_version` to clients, so it has to match the
// package version. A mismatch fails every `zig build` command.
comptime {
    const package = @import("build.zig.zon").version;
    const advertised = @import("src/mcp.zig").server_version;
    if (!std.mem.eql(u8, package, advertised)) {
        @compileError("version mismatch: build.zig.zon has " ++ package ++ ", but server_version in src/mcp.zig is " ++ advertised);
    }
}

// Although this function looks imperative, it does not perform the build
// directly and instead it mutates the build graph (`b`) that will be then
// executed by an external runner. The functions in `std.Build` implement a DSL
// for defining build steps and express dependencies between them, allowing the
// build runner to parallelize the build automatically (and the cache system to
// know when a step doesn't need to be re-run).
pub fn build(b: *std.Build) void {
    // Standard target options allow the person running `zig build` to choose
    // what target to build for. Here we do not override the defaults, which
    // means any target is allowed, and the default is native. Other options
    // for restricting supported target set are available.
    const target = b.standardTargetOptions(.{});
    // Standard optimization options allow the person running `zig build` to select
    // between debug, safe, fast, and small. Here we do not
    // set a preferred release mode, allowing the user to decide how to optimize.
    const optimize = b.standardOptimizeOption(.{});
    // It's also possible to define more custom flags to toggle optional features
    // of this build script using `b.option()`. All defined flags (including
    // target and optimize options) will be listed when running `zig build --help`
    // in this directory.

    // SQLite is linked statically from Homebrew (ADR 0001), so the built
    // binary needs neither Homebrew nor a matching system library at runtime.
    const sqlite_prefix = b.option(
        []const u8,
        "sqlite-prefix",
        "Prefix of the SQLite install to link statically (default: /opt/homebrew/opt/sqlite)",
    ) orelse "/opt/homebrew/opt/sqlite";

    const mod = b.addModule("tp_quicken_mcp", .{
        // The root source file is the "entry point" of this module. Users of
        // this module will only be able to access public declarations contained
        // in this file, which means that if you have declarations that you
        // intend to expose to consumers that were defined in other files part
        // of this module, you will have to make sure to re-export them from
        // the root file.
        .root_source_file = b.path("src/root.zig"),
        // Later on we'll use this module as the root module of a test executable
        // which requires us to specify a target.
        .target = target,
        .link_libc = true,
    });
    mod.addObjectFile(.{ .cwd_relative = b.pathJoin(&.{ sqlite_prefix, "lib", "libsqlite3.a" }) });

    // Here we define an executable. An executable needs to have a root module
    // which needs to expose a `main` function. While we could add a main function
    // to the module defined above, it's sometimes preferable to split business
    // logic and the CLI into two separate modules.
    //
    // If your goal is to create a Zig library for others to use, consider if
    // it might benefit from also exposing a CLI tool. A parser library for a
    // data serialization format could also bundle a CLI syntax checker, for example.
    //
    // If instead your goal is to create an executable, consider if users might
    // be interested in also being able to embed the core functionality of your
    // program in their own executable in order to avoid the overhead involved in
    // subprocessing your CLI tool.
    //
    // If neither case applies to you, feel free to delete the declaration you
    // don't need and to put everything under a single module.

    const exe = b.addExecutable(.{
        .name = "tp_quicken_mcp",
        .root_module = b.createModule(.{
            // b.createModule defines a new module just like b.addModule but,
            // unlike b.addModule, it does not expose the module to consumers of
            // this package, which is why in this case we don't have to give it a name.
            .root_source_file = b.path("src/main.zig"),
            // Target and optimization levels must be explicitly wired in when
            // defining an executable or library (in the root module), and you
            // can also hardcode a specific target for an executable or library
            // definition if desireable (e.g. firmware for embedded devices).
            .target = target,
            .optimize = optimize,
            // List of modules available for import in source files part of the
            // root module.
            .imports = &.{
                // Here "tp_quicken_mcp" is the name you will use in your source code to
                // import this module (e.g. `@import("tp_quicken_mcp")`). The name is
                // repeated because you are allowed to rename your imports, which
                // can be extremely useful in case of collisions (which can happen
                // importing modules from different packages).
                .{ .name = "tp_quicken_mcp", .module = mod },
            },
        }),
    });

    // This declares intent for the executable to be installed into the
    // install prefix when running `zig build` (i.e. when executing the default
    // step). By default the install prefix is `zig-out/` but can be overridden
    // by passing `--prefix` or `-p`.
    b.installArtifact(exe);

    // This creates a top level step. Top level steps have a name and can be
    // invoked by name when running `zig build` (e.g. `zig build run`).
    // This will evaluate the `run` step rather than the default step.
    // For a top level step to actually do something, it must depend on other
    // steps (e.g. a Run step, as we will see in a moment).
    const run_step = b.step("run", "Run the app");

    // This creates a RunArtifact step in the build graph. A RunArtifact step
    // invokes an executable compiled by Zig. Steps will only be executed by the
    // runner if invoked directly by the user (in the case of top level steps)
    // or if another step depends on it, so it's up to you to define when and
    // how this Run step will be executed. In our case we want to run it when
    // the user runs `zig build run`, so we create a dependency link.
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // By making the run step depend on the default step, it will be run from the
    // installation directory rather than directly from within the cache directory.
    run_cmd.step.dependOn(b.getInstallStep());

    // This allows the user to pass arguments to the application in the build
    // command itself, like this: `zig build run -- arg1 arg2 etc`
    run_cmd.addPassthruArgs();

    // Creates an executable that will run `test` blocks from the provided module.
    // Here `mod` needs to define a target, which is why earlier we made sure to
    // set the releative field.
    const mod_tests = b.addTest(.{
        .root_module = mod,
    });

    // A run step that will run the test executable.
    const run_mod_tests = b.addRunArtifact(mod_tests);

    // Creates an executable that will run `test` blocks from the executable's
    // root module. Note that test executables only test one module at a time,
    // hence why we have to create two separate ones.
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });

    // A run step that will run the second test executable.
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // A top level step for running all tests. dependOn can be called multiple
    // times and since the two run steps do not depend on one another, this will
    // make the two of them run in parallel.
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);

    // install-local and the per-client install steps, ported from
    // tp-things3-mcp. `install` is taken by the default step (which honours
    // --prefix), so the fixed-destination copy gets its own name.
    //
    // Without HOME (some sandboxes and CI runners) building and testing still
    // work, and each install step fails with a message instead of running.
    const home = b.graph.environ_map.get("HOME");
    var install_local: ?*std.Build.Step = null;
    var installed_bin: []const u8 = "";
    if (home) |h| {
        const bin_dir = b.pathJoin(&.{ h, ".local", "bin" });
        installed_bin = b.pathJoin(&.{ bin_dir, exe.name });

        const make_bin_dir = b.addSystemCommand(&.{ "mkdir", "-p", bin_dir });
        make_bin_dir.has_side_effects = true;

        const copy_exe = b.addSystemCommand(&.{ "install", "-m", "755" });
        copy_exe.addFileArg(exe.getEmittedBin());
        copy_exe.addArg(installed_bin);
        copy_exe.has_side_effects = true;
        copy_exe.step.dependOn(&make_bin_dir.step);
        b.step("install-local", "Install the server into $HOME/.local/bin").dependOn(&copy_exe.step);
        install_local = &copy_exe.step;

        const remove_exe = b.addSystemCommand(&.{ "rm", "-f", installed_bin });
        remove_exe.has_side_effects = true;
        b.step("uninstall-local", "Remove the server from $HOME/.local/bin").dependOn(&remove_exe.step);
    } else {
        const no_home = b.addFail("HOME is not set, so the install and uninstall steps have nowhere to work");
        for ([_][]const u8{
            "install-local",          "uninstall-local",
            "install-claude-desktop", "uninstall-claude-desktop",
            "install-claude-code",    "uninstall-claude-code",
            "install-chatgpt",        "uninstall-chatgpt",
        }) |name| b.step(name, "Unavailable: HOME is not set").dependOn(&no_home.step);
    }
    addClientSteps(b, home, installed_bin, install_local, test_step);

    // `zig build clean` deletes the project-local install dir and cache so the
    // next build recompiles everything, including dependency modules (compiled
    // dependency artifacts live in the local cache). Paths are pinned to the
    // build root on purpose: a custom `--prefix` (e.g. /usr/local) is never
    // removed. The global package cache (fetched dependency sources, shared
    // across projects) is left alone; it holds sources, not build outputs.
    const clean_step = b.step("clean", "Remove zig-out and .zig-cache for a full rebuild");
    const clean_cmd = b.addSystemCommand(&.{ "rm", "-rf" });
    clean_cmd.addDirectoryArg(b.path("zig-out"));
    clean_cmd.addDirectoryArg(b.path(".zig-cache"));
    clean_step.dependOn(&clean_cmd.step);

    // Just like flags, top level steps are also listed in the `--help` menu.
    //
    // The Zig build system is entirely implemented in userland, which means
    // that it cannot hook into private compiler APIs. All compilation work
    // orchestrated by the build system will result in other Zig compiler
    // subcommands being invoked with the right flags defined. You can observe
    // these invocations when one fails (or you pass a flag to increase
    // verbosity) to validate assumptions and diagnose problems.
    //
    // Lastly, the Zig build system is relatively simple and self-contained,
    // and reading its source code will allow you to master it.
}

/// install-<client> / uninstall-<client> steps that register the server from
/// config/mcp.json with each MCP client. Installing first runs install-local,
/// so the client always points at $HOME/.local/bin/tp_quicken_mcp.
/// config/mcp.json holds the user's QUICKEN_DB_PATH and is not committed;
/// copy it from config/mcp.example.json.
fn addClientSteps(b: *std.Build, home_env: ?[]const u8, installed_bin: []const u8, install_local_step: ?*std.Build.Step, test_step: *std.Build.Step) void {
    const helper = b.addExecutable(.{
        .name = "mcp_config",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/mcp_config.zig"),
            .target = b.graph.host,
        }),
    });
    const template = b.path("config/mcp.json");

    const helper_tests = b.addTest(.{ .root_module = helper.root_module });
    test_step.dependOn(&b.addRunArtifact(helper_tests).step);

    // The helper's tests need no home directory; the steps below do.
    const home = home_env orelse return;
    const install_local = install_local_step.?;

    // Claude Desktop: mcpServers in its JSON config.
    const desktop_config = b.pathJoin(&.{ home, "Library", "Application Support", "Claude", "claude_desktop_config.json" });
    const desktop = b.addRunArtifact(helper);
    desktop.addArg("install-json");
    desktop.addFileArg(template);
    desktop.addArgs(&.{ installed_bin, desktop_config });
    desktop.has_side_effects = true;
    desktop.step.dependOn(install_local);
    b.step("install-claude-desktop", "Install the server and add it to Claude Desktop (restart Claude afterwards)").dependOn(&desktop.step);

    const desktop_off = b.addRunArtifact(helper);
    desktop_off.addArg("uninstall-json");
    desktop_off.addFileArg(template);
    desktop_off.addArg(desktop_config);
    desktop_off.has_side_effects = true;
    b.step("uninstall-claude-desktop", "Remove the server from Claude Desktop's config").dependOn(&desktop_off.step);

    // Claude Code: through its own CLI, at user scope. add-json refuses to
    // overwrite, so any previous registration is removed first.
    const code = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\name=$("$0" name "$1")
        \\claude mcp remove --scope user "$name" >/dev/null 2>&1 || true
        \\claude mcp add-json --scope user "$name" "$("$0" entry "$1" "$2")"
    });
    code.addArtifactArg(helper);
    code.addFileArg(template);
    code.addArg(installed_bin);
    code.has_side_effects = true;
    code.step.dependOn(install_local);
    b.step("install-claude-code", "Install the server and register it with Claude Code (user scope)").dependOn(&code.step);

    const code_off = b.addSystemCommand(&.{
        "/bin/sh", "-c",
        \\set -e
        \\command -v claude >/dev/null || { echo "claude (Claude Code) is not on PATH" >&2; exit 1; }
        \\claude mcp remove --scope user "$("$0" name "$1")"
    });
    code_off.addArtifactArg(helper);
    code_off.addFileArg(template);
    code_off.has_side_effects = true;
    b.step("uninstall-claude-code", "Unregister the server from Claude Code (user scope)").dependOn(&code_off.step);

    // ChatGPT desktop app (and Codex CLI): [mcp_servers.*] in config.toml.
    const codex_home = b.graph.environ_map.get("CODEX_HOME") orelse b.pathJoin(&.{ home, ".codex" });
    const codex_config = b.pathJoin(&.{ codex_home, "config.toml" });
    const chatgpt = b.addRunArtifact(helper);
    chatgpt.addArg("install-toml");
    chatgpt.addFileArg(template);
    chatgpt.addArgs(&.{ installed_bin, codex_config });
    chatgpt.has_side_effects = true;
    chatgpt.step.dependOn(install_local);
    b.step("install-chatgpt", "Install the server and add it to ChatGPT/Codex (~/.codex/config.toml)").dependOn(&chatgpt.step);

    const chatgpt_off = b.addRunArtifact(helper);
    chatgpt_off.addArg("uninstall-toml");
    chatgpt_off.addFileArg(template);
    chatgpt_off.addArg(codex_config);
    chatgpt_off.has_side_effects = true;
    b.step("uninstall-chatgpt", "Remove the server from ChatGPT/Codex's config.toml").dependOn(&chatgpt_off.step);
}
