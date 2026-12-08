const tabs = document.querySelector('.preview-tabs');
const buttons = [...tabs.querySelectorAll('[role="tab"]')];

function selectTab(selected, moveFocus) {
  for (const button of buttons) {
    const active = button === selected;
    const panel = document.getElementById(button.getAttribute('aria-controls'));
    button.setAttribute('aria-selected', String(active));
    button.tabIndex = active ? 0 : -1;
    panel.hidden = !active;
    panel.setAttribute('role', 'tabpanel');
    panel.setAttribute('aria-labelledby', button.id);
    panel.tabIndex = 0;
  }
  if (moveFocus) selected.focus();
}

tabs.hidden = false;
selectTab(buttons[0], false);
for (const button of buttons) {
  button.addEventListener('click', () => selectTab(button, false));
  button.addEventListener('keydown', (event) => {
    const index = buttons.indexOf(button);
    let next;
    switch (event.key) {
      case 'ArrowRight': next = (index + 1) % buttons.length; break;
      case 'ArrowLeft': next = (index + buttons.length - 1) % buttons.length; break;
      case 'Home': next = 0; break;
      case 'End': next = buttons.length - 1; break;
      default: return;
    }
    event.preventDefault();
    selectTab(buttons[next], true);
  });
}
