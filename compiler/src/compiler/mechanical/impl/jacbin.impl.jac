impl sealed -> bool {
    return bool(os.environ.get("JAC_APP_OVERLAY_OFF"));
}

impl _embedded -> tuple[list[str], str] {
    try {
        import jaclang;
        jf = getattr(jaclang, "__file__", None);
    } except Exception {
        return ([], "");
    }
    if not jf {
        return ([], "");
    }
    pkg = os.path.dirname(os.path.abspath(str(jf)));
    if not os.path.isfile(os.path.join(pkg, "__main__.py")) {
        return ([], "");
    }
    site = os.path.dirname(pkg);
    base = str(getattr(sys, "base_prefix", "") or "");
    ver = "python" + str(sys.version_info[0]) + "." + str(sys.version_info[1]);
    for cand in [
        os.path.join(base, "bin", ver),
        os.path.join(base, "bin", "python3"),
        os.path.join(base, "python.exe"),
        os.path.join(base, "bin", "python.exe"),
    ] {
        if base and os.path.isfile(cand) {
            return ([cand, "-m", "jaclang"], site);
        }
    }
    return ([], "");
}

impl _installed -> list[str] {
    env = os.environ.get("SIGIL_JAC", "");
    if env and os.path.isfile(env) {
        return [env];
    }
    w = shutil.which("jac");
    if w {
        return [str(w)];
    }
    home = os.path.expanduser("~/.local/bin/jac");
    return [home] if os.path.isfile(home) else [];
}

impl jac_command -> tuple[list[str], dict[str, str]] {
    env: dict[str, str] = dict(os.environ);
    forced = os.environ.get("SIGIL_JAC", "");
    if forced and os.path.isfile(forced) {
        return ([forced], env);
    }
    (emb, site) = _embedded();
    inst = _installed();
    if inst and not (sealed() and emb) {
        return (inst, env);
    }
    if emb {
        for k in ["JAC_APP_OVERLAY_OFF", "JAC_APP_OVERLAY_LEN"] {
            env.pop(k, None);
        }
        env["PYTHONPATH"] = site;
        return (emb, env);
    }
    return ([], {});
}
