impl _share_builtins {
    for k in TOOLIB_BUILTINS {
        AGIR_BUILTINS[k] = TOOLIB_BUILTINS[k];
    }
    for n in RUNTIMES {
        RUNTIME_TEXTS[n] = RUNTIMES[n];
    }
    register_lowering("adk", AdkLowering);
    register_lowering("maf", MafLowering);
    register_lowering("openai-agents", OpenAIAgentsLowering);
}

impl target_names -> list[str] {
    return sorted([str(n) for n in TARGETS]);
}

impl is_framework_target(target: str) -> bool {
    t = str(target).lower();
    return (t in TARGETS) or (t in TARGET_ALIASES);
}

impl transpile_to(target: str, ir_text: str, name: str = "") -> dict[str, any] {
    _share_builtins();
    return lower_to(target, load_agir(ir_text), name);
}

impl eject_to(target: str, ir_text: str, name: str, out_dir: str) -> dict[str, any] {
    r = transpile_to(target, ir_text, name);
    r["path"] = write_package(
        str(r["source"]), out_dir or os.getcwd(), str(r["root"]), list(r["exports"])
    );
    return r;
}
