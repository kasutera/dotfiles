#!/usr/bin/env bash

install_herdr_app_config() {
    local app_home="${HERDR_APP_HOME:-${HOME}/.config/herdr-app}"
    local config="src/.config/herdr-app"
    local theme="themes/solarized-light.json"

    mkdir -p "${app_home}/themes"
    install_agent_file "${config}/${theme}" "${app_home}/${theme}"
    # App の設定画面からも書き込まれるので、symlink ではなく設定キーをマージする。
    merge_json_config "${config}/settings.json" "${app_home}/settings.json"

    # The App writes these defaults on its first launch and replaces them on updates.
    if [[ ! -f "${app_home}/layouts/main.json" ]]; then
        echo "WARNING: launch Herdr App once, then rerun ./config.sh to install the Agents summary layout" >&2
        return
    fi
    python3 "${PWD}/${config}/install-report-ui.py" "${app_home}"
}
