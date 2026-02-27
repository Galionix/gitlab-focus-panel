(function () {
  'use strict';

  var BTN_ID = 'gitlab-focus-copy-issue-btn';
  var QA_BTN_ID = 'gitlab-focus-qa-issue-btn';
  var WIP_BTN_ID = 'gitlab-focus-wip-issue-btn';
  var ISSUE_PATH_RE = /\/-\/issues\/(\d+)(?:\/|$)/;
  var QA_CONFIG = {
    // Preferred: set once in browser console:
    // localStorage.setItem('gitlab_focus_pat', 'glpat-...')
    // localStorage.setItem('gitlab_focus_self_username', 'your-username')
    // localStorage.setItem('gitlab_focus_qa_username', 'qa-username')
    token:
      (typeof window.GITLAB_FOCUS_PAT === 'string' && window.GITLAB_FOCUS_PAT) ||
      localStorage.getItem('gitlab_focus_pat') ||
      '',
    selfUsername:
      (typeof window.GITLAB_FOCUS_SELF_USERNAME === 'string' && window.GITLAB_FOCUS_SELF_USERNAME) ||
      localStorage.getItem('gitlab_focus_self_username') ||
      '',
    qaUsername:
      (typeof window.GITLAB_FOCUS_QA_USERNAME === 'string' && window.GITLAB_FOCUS_QA_USERNAME) ||
      localStorage.getItem('gitlab_focus_qa_username') ||
      '',
    inProgressLabel: 'In Progress',
    readyLabel: 'Ready for Testing',
    inProgressLabelPattern: /^in\s*progress$/i
  };

  function getIssueIid() {
    var m = window.location.pathname.match(ISSUE_PATH_RE);
    return m ? m[1] : '';
  }

  function getRepoName() {
    var beforeIssues = window.location.pathname.split('/-/issues/')[0] || '';
    var parts = beforeIssues.split('/').filter(Boolean);
    return parts.length ? parts[parts.length - 1] : '';
  }

  function getProjectPath() {
    var beforeIssues = window.location.pathname.split('/-/issues/')[0] || '';
    return beforeIssues.replace(/^\/+|\/+$/g, '');
  }

  function getIssueTitleEl() {
    return (
      document.querySelector('h1[data-testid="issue-title"]') ||
      document.querySelector('.issue-details .title-container h1') ||
      document.querySelector('.issuable-show-container h1') ||
      document.querySelector('h1')
    );
  }

  function getIssueTitleText(titleEl) {
    if (!titleEl) return '';
    return (titleEl.textContent || '').replace(/\s+/g, ' ').trim();
  }

  async function copyText(text) {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
    var ta = document.createElement('textarea');
    ta.value = text;
    ta.style.position = 'fixed';
    ta.style.top = '-9999px';
    document.body.appendChild(ta);
    ta.select();
    var ok = document.execCommand('copy');
    ta.remove();
    return ok;
  }

  function setBtnState(btn, label, ok) {
    btn.textContent = label;
    btn.style.opacity = ok ? '1' : '0.8';
    setTimeout(function () {
      btn.textContent = '⧉';
      btn.style.opacity = '0.92';
    }, 1000);
  }

  function setActionBtnState(btn, label, defaultLabel) {
    btn.textContent = label;
    setTimeout(function () {
      btn.textContent = defaultLabel;
    }, 1200);
  }

  async function gitlabApi(path, method, params) {
    if (!QA_CONFIG.token) {
      throw new Error(
        'No token: set localStorage.setItem("gitlab_focus_pat","glpat-...")'
      );
    }
    if (!QA_CONFIG.selfUsername) {
      throw new Error(
        'No self username: set localStorage.setItem("gitlab_focus_self_username","your-username")'
      );
    }
    if (!QA_CONFIG.qaUsername) {
      throw new Error(
        'No QA username: set localStorage.setItem("gitlab_focus_qa_username","qa-username")'
      );
    }
    var url = '/api/v4' + path;
    var init = {
      method: method || 'GET',
      credentials: 'same-origin',
      headers: {
        'PRIVATE-TOKEN': QA_CONFIG.token
      }
    };
    if (params) {
      init.headers['Content-Type'] = 'application/x-www-form-urlencoded;charset=UTF-8';
      init.body = new URLSearchParams(params).toString();
    }
    var res = await fetch(url, init);
    if (!res.ok) {
      var body = await res.text().catch(function () { return ''; });
      throw new Error('GitLab API ' + res.status + ': ' + body.slice(0, 180));
    }
    return res.json();
  }

  async function setIssueToQa() {
    var projectPath = getProjectPath();
    var iid = getIssueIid();
    if (!projectPath || !iid) {
      throw new Error('Issue context not found');
    }

    var project = await gitlabApi('/projects/' + encodeURIComponent(projectPath), 'GET');
    var projectId = project.id;
    if (!projectId) throw new Error('Project ID not found');

    var issue = await gitlabApi('/projects/' + projectId + '/issues/' + iid, 'GET');
    var labels = Array.isArray(issue.labels) ? issue.labels.slice() : [];

    labels = labels.filter(function (l) {
      return !QA_CONFIG.inProgressLabelPattern.test(String(l || '').trim());
    });
    if (!labels.some(function (l) { return l === QA_CONFIG.readyLabel; })) {
      labels.push(QA_CONFIG.readyLabel);
    }

    var users = await gitlabApi(
      '/users?username=' + encodeURIComponent(QA_CONFIG.qaUsername),
      'GET'
    );
    if (!Array.isArray(users) || users.length === 0 || !users[0].id) {
      throw new Error('QA user not found: ' + QA_CONFIG.qaUsername);
    }
    var qaUserId = users[0].id;

    await gitlabApi('/projects/' + projectId + '/issues/' + iid, 'PUT', {
      labels: labels.join(','),
      assignee_ids: String(qaUserId)
    });
  }

  async function setIssueToWip() {
    var projectPath = getProjectPath();
    var iid = getIssueIid();
    if (!projectPath || !iid) {
      throw new Error('Issue context not found');
    }

    var project = await gitlabApi('/projects/' + encodeURIComponent(projectPath), 'GET');
    var projectId = project.id;
    if (!projectId) throw new Error('Project ID not found');

    var issue = await gitlabApi('/projects/' + projectId + '/issues/' + iid, 'GET');
    var labels = Array.isArray(issue.labels) ? issue.labels.slice() : [];
    labels = labels.filter(function (l) {
      return !QA_CONFIG.inProgressLabelPattern.test(String(l || '').trim());
    });
    labels.push(QA_CONFIG.inProgressLabel);

    var users = await gitlabApi(
      '/users?username=' + encodeURIComponent(QA_CONFIG.selfUsername),
      'GET'
    );
    if (!Array.isArray(users) || users.length === 0 || !users[0].id) {
      throw new Error('Self user not found: ' + QA_CONFIG.selfUsername);
    }
    var selfUserId = users[0].id;

    await gitlabApi('/projects/' + projectId + '/issues/' + iid, 'PUT', {
      labels: labels.join(','),
      assignee_ids: String(selfUserId)
    });
  }

  function ensureButton() {
    var iid = getIssueIid();
    if (!iid) return;

    var titleEl = getIssueTitleEl();
    if (!titleEl) return;

    var container = titleEl.parentElement || titleEl;
    if (!container) return;

    if (document.getElementById(BTN_ID)) return;

    var btn = document.createElement('button');
    btn.id = BTN_ID;
    btn.type = 'button';
    btn.textContent = '⧉';
    btn.title = 'Copy issue as repo#iid: title';
    btn.style.marginLeft = '8px';
    btn.style.padding = '2px 6px';
    btn.style.fontSize = '12px';
    btn.style.lineHeight = '1.2';
    btn.style.borderRadius = '6px';
    btn.style.border = '1px solid rgba(255,255,255,0.24)';
    btn.style.background = 'transparent';
    btn.style.color = 'inherit';
    btn.style.cursor = 'pointer';
    btn.style.opacity = '0.92';

    btn.addEventListener('click', async function (e) {
      e.preventDefault();
      e.stopPropagation();
      var repo = getRepoName();
      var currentIid = getIssueIid();
      var title = getIssueTitleText(getIssueTitleEl());
      if (!repo || !currentIid || !title) {
        setBtnState(btn, '✕', false);
        return;
      }
      var out = repo + '#' + currentIid + ': ' + title;
      try {
        await copyText(out);
        setBtnState(btn, '✓', true);
      } catch (_) {
        setBtnState(btn, '✕', false);
      }
    });

    container.appendChild(btn);

    if (!document.getElementById(QA_BTN_ID)) {
      var qaBtn = document.createElement('button');
      qaBtn.id = QA_BTN_ID;
      qaBtn.type = 'button';
      qaBtn.textContent = 'QA';
      qaBtn.title = 'Assign to QA + remove In Progress + add Ready for Testing';
      qaBtn.style.marginLeft = '6px';
      qaBtn.style.padding = '2px 6px';
      qaBtn.style.fontSize = '12px';
      qaBtn.style.lineHeight = '1.2';
      qaBtn.style.borderRadius = '6px';
      qaBtn.style.border = '1px solid rgba(255,255,255,0.24)';
      qaBtn.style.background = 'transparent';
      qaBtn.style.color = 'inherit';
      qaBtn.style.cursor = 'pointer';
      qaBtn.style.opacity = '0.92';
      qaBtn.addEventListener('click', async function (e) {
        e.preventDefault();
        e.stopPropagation();
        qaBtn.textContent = '...';
        try {
          await setIssueToQa();
          setActionBtnState(qaBtn, '✓', 'QA');
        } catch (err) {
          console.error('[gitlab-focus] QA action failed', err);
          setActionBtnState(qaBtn, '✕', 'QA');
          alert('QA action failed: ' + (err && err.message ? err.message : String(err)));
        }
      });
      container.appendChild(qaBtn);
    }

    if (!document.getElementById(WIP_BTN_ID)) {
      var wipBtn = document.createElement('button');
      wipBtn.id = WIP_BTN_ID;
      wipBtn.type = 'button';
      wipBtn.textContent = 'WIP';
      wipBtn.title = 'Assign to me + set In Progress';
      wipBtn.style.marginLeft = '4px';
      wipBtn.style.padding = '1px 5px';
      wipBtn.style.fontSize = '11px';
      wipBtn.style.lineHeight = '1.1';
      wipBtn.style.borderRadius = '6px';
      wipBtn.style.border = '1px solid rgba(255,255,255,0.24)';
      wipBtn.style.background = 'transparent';
      wipBtn.style.color = 'inherit';
      wipBtn.style.cursor = 'pointer';
      wipBtn.style.opacity = '0.92';
      wipBtn.addEventListener('click', async function (e) {
        e.preventDefault();
        e.stopPropagation();
        wipBtn.textContent = '...';
        try {
          await setIssueToWip();
          setActionBtnState(wipBtn, '✓', 'WIP');
        } catch (err) {
          console.error('[gitlab-focus] WIP action failed', err);
          setActionBtnState(wipBtn, '✕', 'WIP');
          alert('WIP action failed: ' + (err && err.message ? err.message : String(err)));
        }
      });
      container.appendChild(wipBtn);
    }
  }

  function run() {
    ensureButton();
  }

  var mo = new MutationObserver(function () {
    run();
  });
  mo.observe(document.documentElement, { childList: true, subtree: true });

  var originalPushState = history.pushState;
  history.pushState = function () {
    var ret = originalPushState.apply(this, arguments);
    setTimeout(run, 0);
    return ret;
  };
  window.addEventListener('popstate', run);
  window.addEventListener('hashchange', run);

  run();
})();
