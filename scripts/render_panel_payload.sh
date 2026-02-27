#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_PATH="${SCRIPT_DIR}/../config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
FETCHER="${SCRIPT_DIR}/fetch_gitlab_data.sh"

read_cfg() {
  local jq_expr="$1"
  local fallback="$2"
  if [[ -f "$CONFIG_PATH" ]] && jq empty "$CONFIG_PATH" >/dev/null 2>&1; then
    jq -r "$jq_expr // \"$fallback\"" "$CONFIG_PATH"
  else
    printf '%s\n' "$fallback"
  fi
}

bg_color="$(read_cfg '.ui.panel_bg_color' 'rgba(18, 18, 18, 0.45)')"
bg_hover_color="$(read_cfg '.ui.panel_bg_hover_color' 'rgba(18, 18, 18, 0.95)')"
text_color="$(read_cfg '.ui.panel_text_color' '#F5F7FA')"
accent_color="$(read_cfg '.ui.panel_accent_color' '#64D2FF')"
font_family="$(read_cfg '.ui.font_family' 'SF Pro Text, -apple-system, BlinkMacSystemFont, Segoe UI, sans-serif')"

payload="$($FETCHER "$CONFIG_PATH")"
state="$(printf '%s' "$payload" | jq -r '.state // "error"')"
in_progress="$(printf '%s' "$payload" | jq -r '.in_progress_count // 0')"
assigned_total="$(printf '%s' "$payload" | jq -r '.assigned_total_count // 0')"
error_message="$(printf '%s' "$payload" | jq -r '.error_message // ""')"
assigned_html=""

if [[ "$state" == "ok" ]]; then
  issues_html="$(printf '%s' "$payload" | jq -r '
    def labels_tooltip:
      ((.label_names // [])
        | map(select(type == "string" and length > 0))
        | if length > 0 then "Labels: " + (join(", ")) else "Labels: none" end);
    .items
    | if (length == 0) then
        "<div class=\"empty\">No issues in progress</div>"
      else
        map(
          "<a class=\"issue\" href=\"/open?url=\(.web_url | @uri)\" title=\"\((labels_tooltip | @html))\" data-labels=\"\((labels_tooltip | @html))\">"
          + "<span class=\"issue-main\">"
          + "<span class=\"meta\">\((.project | @html)) #\(.iid)</span>"
          + "<span class=\"title\">\((.title | @html))</span>"
          + "</span>"
          + "<span class=\"label-dots\">"
          + (
              ((.labels // [])[:5]
                | map("<span class='\''label-dot'\'' style='\''background:" + ((. // "#8B8B8B") | @html) + ";'\''></span>")
                | join(""))
            )
          + "</span>"
          + "</a>"
        ) | join("\n")
      end
  ' )"
  assigned_html="$(printf '%s' "$payload" | jq -r '
    def labels_tooltip:
      ((.label_names // [])
        | map(select(type == "string" and length > 0))
        | if length > 0 then "Labels: " + (join(", ")) else "Labels: none" end);
    .assigned_items
    | if (length == 0) then
        "<div class=\"assigned-empty\">No assigned issues</div>"
      else
        map(
          "<a class=\"assigned-issue\" href=\"/open?url=\(.web_url | @uri)\" title=\"\((labels_tooltip | @html))\" data-labels=\"\((labels_tooltip | @html))\">"
          + "<span class=\"assigned-main\">"
          + "<span class=\"assigned-meta\">\((.project | @html)) #\(.iid)</span>"
          + "<span class=\"assigned-title\">\((.title | @html))</span>"
          + "</span>"
          + "<span class=\"label-dots\">"
          + (
              ((.labels // [])[:5]
                | map("<span class='\''label-dot'\'' style='\''background:" + ((. // "#8B8B8B") | @html) + ";'\''></span>")
                | join(""))
            )
          + "</span>"
          + "</a>"
        ) | join("\n")
      end
  ' )"
elif [[ "$state" == "outside_work_hours" ]]; then
  issues_html='<div class="outside">Outside work hours</div>'
  assigned_html='<div class="assigned-empty">Outside work hours</div>'
else
  escaped_error="$(printf '%s' "$error_message" | jq -Rr '@html')"
  issues_html="<div class=\"error\">GitLab sync error</div><div class=\"error-sub\">${escaped_error}</div>"
  assigned_html='<div class="assigned-empty">Unavailable</div>'
fi

cat <<HTML
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>GitLab Focus Panel</title>
<style>
  * {
    box-sizing: border-box;
  }
  html {
    background: transparent;
    width: 100%;
    max-width: 100vw;
    overflow: hidden;
  }
  :root {
    --bg: ${bg_color};
    --bg-hover: ${bg_hover_color};
    --text: ${text_color};
    --accent: ${accent_color};
    --font: ${font_family};
  }
  body {
    margin: 0;
    padding: 0;
    color: var(--text);
    font-family: var(--font);
    background: transparent;
    overflow: hidden;
    width: 100%;
    max-width: 100vw;
    box-sizing: border-box;
  }
  .root {
    padding-top: 0;
    width: 100%;
    max-width: 520px;
    box-sizing: border-box;
  }
  .panel {
    display: block;
    vertical-align: top;
    background: transparent;
    border: 0;
    border-radius: 9px;
    backdrop-filter: none;
    -webkit-backdrop-filter: none;
    min-width: 0;
    max-width: 100%;
    width: 100%;
    box-sizing: border-box;
    box-shadow: none;
    transition: none;
    opacity: 1;
  }
  .header {
    padding: 2px 3px;
    border-bottom: 0;
    font-size: 11px;
    font-weight: 650;
    width: 100%;
    overflow: hidden;
    position: relative;
  }
  .header-row {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 4px;
    min-width: 0;
  }
  .header-actions {
    display: inline-flex;
    align-items: center;
    gap: 3px;
    min-width: 0;
  }
  .header-stats {
    min-width: 0;
    overflow: hidden;
    white-space: nowrap;
    text-overflow: ellipsis;
  }
  .standup-days {
    width: 20px;
    height: 14px;
    min-width: 20px;
    border: 0;
    border-radius: 4px;
    background: rgba(255,255,255,0.1);
    color: var(--text);
    font-size: 9px;
    line-height: 1;
    text-align: center;
    padding: 0;
    outline: none;
  }
  .standup-days::placeholder {
    color: rgba(255,255,255,0.5);
  }
  .suggestions-topn {
    width: 20px;
    height: 14px;
    min-width: 20px;
    border: 0;
    border-radius: 4px;
    background: rgba(85, 210, 255, 0.16);
    color: var(--text);
    font-size: 9px;
    line-height: 1;
    text-align: center;
    padding: 0;
    outline: none;
  }
  .suggestions-topn::placeholder {
    color: rgba(85,210,255,0.7);
  }
  .refresh-btn {
    border: 0;
    background: transparent;
    color: var(--text);
    width: 14px;
    height: 14px;
    min-width: 14px;
    min-height: 14px;
    padding: 0;
    margin: 0;
    cursor: pointer;
    opacity: 0.85;
    display: inline-flex;
    align-items: center;
    justify-content: center;
  }
  .refresh-btn:hover {
    opacity: 1;
  }
  .refresh-btn svg {
    width: 12px;
    height: 12px;
    display: block;
  }
  .header.refreshing::after {
    content: "";
    position: absolute;
    inset: 0;
    background: linear-gradient(
      90deg,
      rgba(255, 255, 255, 0.00) 0%,
      rgba(255, 255, 255, 0.18) 45%,
      rgba(255, 255, 255, 0.00) 100%
    );
    animation: header-shimmer 0.9s linear infinite;
    pointer-events: none;
  }
  @keyframes header-shimmer {
    from { transform: translateX(-100%); }
    to { transform: translateX(100%); }
  }
  .header strong { color: var(--accent); }
  .list {
    padding: 1px;
    display: flex;
    flex-direction: column;
    gap: 1px;
    overflow: hidden;
    min-width: 0;
    width: 100%;
    max-width: 100%;
  }
  .issue {
    display: flex;
    align-items: flex-start;
    gap: 2px;
    justify-content: space-between;
    text-decoration: none;
    color: inherit;
    border-radius: 6px;
    padding: 1px 2px;
    background: transparent;
    overflow: hidden;
    min-width: 0;
    width: 100%;
    max-width: 100%;
  }
  .issue-main {
    display: block;
    min-width: 0;
    flex: 1 1 auto;
  }
  .issue:hover {
    background: transparent;
  }
  .meta {
    display: block;
    font-size: 10px;
    opacity: 0.75;
    margin-bottom: 0;
    width: 100%;
    max-width: 100%;
    overflow: hidden;
    white-space: nowrap;
    text-overflow: ellipsis;
  }
  .title {
    display: block;
    width: 100%;
    max-width: 100%;
    font-size: 10px;
    line-height: 1.08;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    min-width: 0;
  }
  .empty, .outside, .error, .error-sub {
    font-size: 10px;
    padding: 2px;
  }
  .error { color: #FFD1D1; font-weight: 650; }
  .error-sub { opacity: 0.85; }
  .assigned-wrap {
    border-top: 0;
    padding: 1px 3px 2px;
    width: 100%;
    max-width: 100%;
    overflow: hidden;
  }
  .assigned-toggle {
    border: 0;
    background: transparent;
    color: var(--text);
    font-size: 10px;
    padding: 1px 3px;
    border-radius: 5px;
    cursor: pointer;
  }
  .assigned-panel {
    margin-top: 1px;
    max-height: 70px;
    overflow-y: auto;
    display: none;
    border-radius: 6px;
    background: transparent;
    padding: 1px;
    width: 100%;
    max-width: 100%;
  }
  .assigned-panel.open {
    display: block;
  }
  .assigned-issue {
    display: flex;
    align-items: flex-start;
    gap: 2px;
    justify-content: space-between;
    text-decoration: none;
    color: inherit;
    border-radius: 5px;
    padding: 1px 2px;
    background: transparent;
    margin-bottom: 1px;
    overflow: hidden;
    min-width: 0;
    width: 100%;
    max-width: 100%;
  }
  .assigned-main {
    display: block;
    min-width: 0;
    flex: 1 1 auto;
  }
  .assigned-issue:last-child {
    margin-bottom: 0;
  }
  .assigned-issue:hover {
    background: transparent;
  }
  .assigned-meta {
    display: block;
    font-size: 9px;
    opacity: 0.72;
    width: 100%;
    max-width: 100%;
    overflow: hidden;
    white-space: nowrap;
    text-overflow: ellipsis;
  }
  .assigned-title {
    display: block;
    width: 100%;
    max-width: 100%;
    font-size: 9px;
    line-height: 1.2;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
    min-width: 0;
  }
  .assigned-empty {
    font-size: 9px;
    opacity: 0.75;
    padding: 1px 2px;
  }
  .label-dots {
    display: flex;
    flex-direction: column;
    gap: 1px;
    width: 4px;
    min-width: 4px;
    align-items: center;
    margin-top: 1px;
  }
  .label-dot {
    width: 4px;
    height: 4px;
    border-radius: 999px;
    display: block;
  }
  .labels-tooltip {
    position: fixed;
    z-index: 9999;
    pointer-events: none;
    font-size: 10px;
    line-height: 1.2;
    color: #fff;
    background: rgba(0, 0, 0, 0.92);
    border: 1px solid rgba(255, 255, 255, 0.22);
    border-radius: 6px;
    padding: 3px 5px;
    max-width: min(320px, calc(100vw - 8px));
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }
</style>
</head>
<body>
  <div class="root">
    <div class="panel">
      <div class="header">
        <div class="header-row">
          <span class="header-stats"><strong>In progress: ${in_progress}</strong> | Assigned total: ${assigned_total}</span>
          <span class="header-actions">
            <input id="standup-days" class="standup-days" type="number" min="1" max="30" step="1" value="1" title="Days. Press Enter to prepare daily report context." aria-label="Days for standup context" />
            <input id="suggestions-topn" class="suggestions-topn" type="text" value="5" title="Task suggestions top N. Enter to run suggestions pipeline." aria-label="Top N tasks for suggestions" />
            <button id="refresh-btn" class="refresh-btn" type="button" title="Refresh now" aria-label="Refresh now">
              <svg viewBox="0 0 24 24" fill="none" aria-hidden="true">
                <path d="M20 12A8 8 0 1 1 17.66 6.34" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"></path>
                <path d="M20 4V10H14" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"></path>
              </svg>
            </button>
          </span>
        </div>
      </div>
      <div class="list">
        ${issues_html}
      </div>
      <div class="assigned-wrap">
        <button id="assigned-toggle" class="assigned-toggle" type="button">Show assigned</button>
        <div id="assigned-panel" class="assigned-panel">
          ${assigned_html}
        </div>
      </div>
    </div>
  </div>
  <div id="labels-tooltip" class="labels-tooltip" hidden></div>
  <script>
    (function () {
      var btn = document.getElementById('assigned-toggle');
      var panel = document.getElementById('assigned-panel');
      var refreshBtn = document.getElementById('refresh-btn');
      var standupDaysInput = document.getElementById('standup-days');
      var suggestionsTopNInput = document.getElementById('suggestions-topn');
      var header = document.querySelector('.header');
      var labelsTooltip = document.getElementById('labels-tooltip');
      var lastRefreshTs = 0;
      var refreshing = false;

      var setLoading = function (value) {
        refreshing = value;
        if (header) {
          if (value) header.classList.add('refreshing');
          else header.classList.remove('refreshing');
        }
      };

      var refreshNow = function () {
        if (refreshing) return;
        var now = Date.now();
        if (now - lastRefreshTs < 15000) return;
        setLoading(true);
        lastRefreshTs = now;
        fetch('/refresh', { cache: 'no-store' })
          .then(function () {
            // Reload panel to get fresh snapshot immediately.
            window.location.href = '/panel.html?t=' + Date.now();
          })
          .catch(function () {
            setLoading(false);
          });
      };

      var prepareStandup = function (days) {
        if (refreshing) return;
        setLoading(true);
        fetch('/run-standup?days=' + encodeURIComponent(String(days)), { cache: 'no-store' })
          .then(function (res) {
            if (!res.ok) throw new Error('prepare failed');
            return fetch('/open-standup', { cache: 'no-store' });
          })
          .then(function () {
            setLoading(false);
          })
          .catch(function () {
            setLoading(false);
          });
      };

      var runSuggestions = function (topN) {
        if (refreshing) return;
        setLoading(true);
        fetch('/run-suggestions?n=' + encodeURIComponent(String(topN)), { cache: 'no-store' })
          .then(function (res) {
            if (!res.ok) throw new Error('run suggestions failed');
            return fetch('/open-suggestions', { cache: 'no-store' });
          })
          .then(function () {
            setLoading(false);
          })
          .catch(function () {
            setLoading(false);
          });
      };

      if (refreshBtn) {
        refreshBtn.addEventListener('click', function (e) {
          e.preventDefault();
          refreshNow();
        });
      }

      if (standupDaysInput) {
        standupDaysInput.addEventListener('keydown', function (e) {
          if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
            e.preventDefault();
            var cur = parseInt((standupDaysInput.value || '').trim(), 10);
            if (!Number.isFinite(cur) || cur < 1) cur = 1;
            if (cur > 30) cur = 30;
            cur = cur + (e.key === 'ArrowUp' ? 1 : -1);
            if (cur < 1) cur = 1;
            if (cur > 30) cur = 30;
            standupDaysInput.value = String(cur);
            return;
          }
          if (e.key !== 'Enter') return;
          e.preventDefault();
          var raw = (standupDaysInput.value || '').trim();
          var days = parseInt(raw, 10);
          if (!Number.isFinite(days) || days < 1) days = 1;
          if (days > 30) days = 30;
          standupDaysInput.value = String(days);
          prepareStandup(days);
        });
      }

      if (suggestionsTopNInput) {
        suggestionsTopNInput.addEventListener('keydown', function (e) {
          if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
            e.preventDefault();
            var current = (suggestionsTopNInput.value || '').trim().toLowerCase();
            if (current === 'all' || current === '*') {
              suggestionsTopNInput.value = '5';
              return;
            }
            var cur = parseInt(current, 10);
            if (!Number.isFinite(cur) || cur < 1) cur = 1;
            if (cur > 100) cur = 100;
            cur = cur + (e.key === 'ArrowUp' ? 1 : -1);
            if (cur < 1) cur = 1;
            if (cur > 100) cur = 100;
            suggestionsTopNInput.value = String(cur);
            return;
          }
          if (e.key !== 'Enter') return;
          e.preventDefault();
          var raw = (suggestionsTopNInput.value || '').trim().toLowerCase();
          var runArg = raw;
          if (runArg === '' ) runArg = '5';
          if (runArg !== 'all' && runArg !== '*') {
            var n = parseInt(runArg, 10);
            if (!Number.isFinite(n) || n < 1) n = 5;
            if (n > 100) n = 100;
            runArg = String(n);
          } else {
            runArg = 'all';
          }
          suggestionsTopNInput.value = runArg;
          runSuggestions(runArg);
        });
      }

      if (!btn || !panel) return;
      btn.addEventListener('click', function () {
        var isOpen = panel.classList.toggle('open');
        btn.textContent = isOpen ? 'Hide assigned' : 'Show assigned';
      });

      var activeLabelLink = null;
      var hideLabelsTooltip = function () {
        activeLabelLink = null;
        if (!labelsTooltip) return;
        labelsTooltip.hidden = true;
        labelsTooltip.textContent = '';
      };
      var placeLabelsTooltip = function (event) {
        if (!labelsTooltip || labelsTooltip.hidden) return;
        var x = event.clientX + 8;
        var y = event.clientY + 8;
        labelsTooltip.style.left = x + 'px';
        labelsTooltip.style.top = y + 'px';
      };
      document.addEventListener('mouseover', function (e) {
        var link = e.target.closest('a.issue, a.assigned-issue');
        if (!link || !labelsTooltip) return;
        var labels = (link.getAttribute('data-labels') || '').trim();
        if (!labels) return;
        activeLabelLink = link;
        labelsTooltip.textContent = labels;
        labelsTooltip.hidden = false;
        placeLabelsTooltip(e);
      });
      document.addEventListener('mousemove', function (e) {
        if (!activeLabelLink) return;
        placeLabelsTooltip(e);
      });
      document.addEventListener('mouseout', function (e) {
        if (!activeLabelLink) return;
        var related = e.relatedTarget;
        if (related && activeLabelLink.contains(related)) return;
        hideLabelsTooltip();
      });

      document.addEventListener('click', function (e) {
        var link = e.target.closest('a.issue, a.assigned-issue');
        if (!link) return;
        hideLabelsTooltip();
        var href = link.getAttribute('href') || '';
        if (!href.startsWith('/open?url=')) return;
        e.preventDefault();
        fetch(href).catch(function () {
          window.location.href = href;
        });
      });
    })();
  </script>
</body>
</html>
HTML
