// Native enhancements activate only after the pywebview bridge is ready.
(() => {
  window.copyWorkbenchText = async (text) => {
    if (window.pywebview?.api?.copy_text) return window.pywebview.api.copy_text(text);
    return navigator.clipboard.writeText(text);
  };
  function enableDesktop() {
    const button = document.getElementById('choose-project-folder');
    if (!button || button.dataset.desktopReady || !window.pywebview?.api?.choose_repository) return;
    button.dataset.desktopReady = 'true';
    button.hidden = false;
    button.addEventListener('click', async () => {
      button.disabled = true;
      try {
        const path = await window.pywebview.api.choose_repository();
        if (path) {
          const input = document.querySelector('#project-form input[name="path"]');
          input.value = path;
          input.dispatchEvent(new Event('input', { bubbles: true }));
        }
      } catch (error) { toast(`选择文件夹失败：${error.message}`, true); }
      finally { button.disabled = false; }
    });
  }
  window.addEventListener('pywebviewready', enableDesktop, { once: true });
  document.addEventListener('DOMContentLoaded', enableDesktop, { once: true });
})();
