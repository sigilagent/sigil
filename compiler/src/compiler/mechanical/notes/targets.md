# targets

## target_names

The framework targets `lower` accepts (canonical names), for help text and errors.

## transpile_to

AG-IR text -> {source, deviations, root, target, exports}: one Python module.

## eject_to

AG-IR text -> a package on disk: <out_dir>/<root>/agent.py (+ __init__.py exporting
the target's entry objects). Adds "path" to the result.
