# sigil, the Sigil compiler, as an image: the way to run it where there is no
# build for the machine (Intel Macs, Alpine).
#
#   docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigil check agent.agir
#   docker run --rm -v "$PWD:/work" ghcr.io/sigilagent/sigil lower agent.agir --target adk -o out
#
# Works the same under Podman. The build context is a directory holding `sigil/`,
# the app `neojac build sigil` writes to dist/sigil/ for the image's architecture
# (the launcher `sigil` and, in @app/, the compiler with the Python it runs on):
#
#   docker build -f docker/Dockerfile -t sigil dist      # from compiler/
#
# sigil opens no connection, so `--network none` is always safe, and it runs as
# any user (`--user "$(id -u):$(id -g)"` makes the files it writes into /work
# yours). It writes nothing but what it is asked to, so `--read-only` works too.
# Pinned, release and digest (the multi-arch index), so a release's image is built
# on the base it was tested on; compiler.yml runs the build on the same one. Move
# both together, by hand.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979

COPY sigil /opt/sigil

ENV HOME=/tmp
RUN chmod -R a+rX /opt/sigil \
 && mkdir -p /work \
 && /opt/sigil/sigil version

LABEL org.opencontainers.image.title="sigil" \
      org.opencontainers.image.description="Sigil, the agent compiler: checks an AG-IR and lowers it to Jac, Google ADK, the OpenAI Agents SDK or Microsoft Agent Framework. No model call." \
      org.opencontainers.image.source="https://github.com/sigilagent/sigil" \
      org.opencontainers.image.licenses="MIT"

USER 65532:65532
WORKDIR /work
ENTRYPOINT ["/opt/sigil/sigil"]
CMD ["help"]
