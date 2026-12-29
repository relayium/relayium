export function validPersonalPassword(value: string) {
  return /^[0-9]{6}$/.test(value);
}

export function generateCollectionCode(current = "", previous = "") {
  // A uniformly sampled 20-bit integer covers the six-digit range.
  const sample = new Uint32Array(1);
  for (;;) {
    const number = crypto.getRandomValues(sample)[0] & 0xfffff;
    if (number >= 1_000_000) continue;
    const value = String(number).padStart(6, "0");
    if (value !== current && value !== previous) return value;
  }
}

export function validCollectionPassword(value: string) {
  const length = new TextEncoder().encode(value).length;
  return length >= 6 && length <= 72;
}

export function invitationIntro(zh: boolean) {
  return zh
    ? "请在浏览器中打开下面的链接，把文件上传给我。谢谢！"
    : "Please open the link below in your browser to send me your files. Thank you!";
}

// Only the introduction is editable. Attach the current address and access
// instructions at copy time so an edit or reset cannot retain a previous PIN.
export function invitationText(intro: string, url: string, zh: boolean,
  kind: "pin" | "password" | "none", include: boolean, secret: string): string | undefined {
  const lines = [intro.trim(), url];
  if (!lines[0] || !url) return;
  if (kind !== "none") {
    if (include) {
      if (kind === "pin" ? !/^\d{6}$/.test(secret) : !validCollectionPassword(secret)) return;
      const label = kind === "pin" ? (zh ? "提交 PIN：" : "Submission PIN: ")
        : (zh ? "访问密码：" : "Password: ");
      lines.push(label + secret);
    } else {
      lines.push(kind === "pin"
        ? (zh ? "我会另外发送六位 PIN。" : "I’ll send the six-digit PIN separately.")
        : (zh ? "我会另外发送访问密码。" : "I’ll send the password separately."));
    }
  }
  return lines.join("\n");
}
