#!/usr/bin/env bash

install_herdr_app_config() {
    local app_home="${HERDR_APP_HOME:-${HOME}/.config/herdr-app}"
    local config="src/.config/herdr-app"
    local file

    for file in \
        themes/solarized-light.json \
        layouts/dotfiles-work.json \
        mods/dotfiles-work-agents/main.js \
        mods/dotfiles-work-agents/mod.json; do
        mkdir -p "${app_home}/${file%/*}"
        install_agent_file "${config}/${file}" "${app_home}/${file}"
    done
    # App の設定画面からも書き込まれるので、symlink ではなく設定キーをマージする。
    merge_json_config "${config}/settings.json" "${app_home}/settings.json"
}
