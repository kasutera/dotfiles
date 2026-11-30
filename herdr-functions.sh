#!/usr/bin/env bash

install_herdr_app_config() {
    local app_home="${HERDR_APP_HOME:-${HOME}/.config/herdr-app}"
    local config="src/.config/herdr-app"
    local file alerts="mods/better-alerts"

    # Better Alerts is vendored unmodified from munza/herdr-mods at 35425e69d48523e8d90cfb7611524b0af8827e24.
    # Relative imports must resolve inside the installed mod directory.
    mkdir -p "${app_home}/${alerts}" || return
    for file in main.js words.js settings.js mod.json mod.schema.json LICENSE NOTICE; do
        cp "${config}/${alerts}/${file}" "${app_home}/${alerts}/${file}" || return
    done
    if [[ "$(uname -s)" == Darwin ]]; then
        sh "${config}/${alerts}/helper/build.sh" "${app_home}/${alerts}/bin" || return
    fi

    for file in \
        themes/solarized-light.json \
        layouts/workbench.json \
        mods/workbench-agents/main.js \
        mods/workbench-agents/mod.json; do
        mkdir -p "${app_home}/${file%/*}"
        install_agent_file "${config}/${file}" "${app_home}/${file}"
    done

    # Iosevka faces with the Japanese glyphs from Sarasa Term J.
    mkdir -p "${app_home}/fonts" || return
    tar -xzf "${config}/TerminalExtendedJ.tar.gz" -C "${app_home}/fonts" || return
    cp "${config}/LICENSE.iosevka" "${config}/LICENSE.sarasa" "${app_home}/fonts/" || return

    # App の設定画面からも書き込まれるので、symlink ではなく設定キーをマージする。
    merge_json_config "${config}/settings.json" "${app_home}/settings.json"
}
