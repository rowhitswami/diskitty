// The site works without this. It only adds a button that copies a command.
for (const block of document.querySelectorAll('article pre')) {
  const words = block.closest('article').dataset;
  const frame = document.createElement('div');
  frame.className = 'code';
  block.replaceWith(frame);
  const button = document.createElement('button');
  button.type = 'button';
  button.textContent = words.copy;
  button.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(block.querySelector('code').textContent.trim());
      button.textContent = words.copied;
    } catch {
      button.textContent = words.failed;
    }
    setTimeout(() => (button.textContent = words.copy), 2000);
  });
  frame.append(block, button);
}
