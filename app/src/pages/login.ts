import { supabase } from '../lib/supabaseClient';
import { navigate } from '../router';

export async function renderLogin(root: HTMLElement): Promise<void> {
  root.innerHTML = `
    <div class="auth-screen">
      <h1>Finanças</h1>
      <form id="login-form" class="form">
        <label>E-mail<input type="email" name="email" required autocomplete="username"></label>
        <label>Senha<input type="password" name="password" required autocomplete="current-password"></label>
        <button type="submit">Entrar</button>
        <p class="msg erro" id="login-erro" hidden></p>
      </form>
      <form id="mfa-form" class="form" hidden>
        <label>Código do autenticador<input type="text" name="codigo" inputmode="numeric" pattern="[0-9]*" required autocomplete="one-time-code"></label>
        <button type="submit">Confirmar</button>
        <p class="msg erro" id="mfa-erro" hidden></p>
        <button type="button" class="btn-link" id="btn-trocar-conta">Entrar com outra conta</button>
      </form>
      <p class="msg erro" id="sem-mfa" hidden>
        Esta conta ainda não tem verificação em duas etapas (MFA) e o app exige MFA para
        mostrar os dados. Cadastre um fator TOTP pelo painel do Supabase (Authentication)
        e entre de novo.
      </p>
    </div>
  `;

  const loginForm = root.querySelector<HTMLFormElement>('#login-form')!;
  const mfaForm = root.querySelector<HTMLFormElement>('#mfa-form')!;
  const loginErro = root.querySelector<HTMLParagraphElement>('#login-erro')!;
  const mfaErro = root.querySelector<HTMLParagraphElement>('#mfa-erro')!;

  loginForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    loginErro.hidden = true;
    const dados = new FormData(loginForm);

    const { error } = await supabase.auth.signInWithPassword({
      email: String(dados.get('email')),
      password: String(dados.get('password')),
    });

    if (error) {
      loginErro.textContent = error.message;
      loginErro.hidden = false;
      return;
    }

    await afterPasswordStep();
  });

  // O banco exige senha + codigo (aal2). Sessao so com senha fica neste passo.
  async function afterPasswordStep(): Promise<void> {
    const { data: aal } = await supabase.auth.mfa.getAuthenticatorAssuranceLevel();
    if (aal?.currentLevel === 'aal2') {
      navigate('/');
      return;
    }
    loginForm.hidden = true;
    if (aal?.nextLevel === 'aal2') {
      mfaForm.hidden = false;
      mfaForm.querySelector<HTMLInputElement>('input[name="codigo"]')?.focus();
    } else {
      root.querySelector<HTMLParagraphElement>('#sem-mfa')!.hidden = false;
      await supabase.auth.signOut();
      loginForm.hidden = false;
    }
  }

  root.querySelector('#btn-trocar-conta')!.addEventListener('click', async () => {
    await supabase.auth.signOut();
    mfaForm.hidden = true;
    loginForm.hidden = false;
  });

  // Ja existe sessao (ex.: app fechado entre a senha e o codigo): retoma do passo certo.
  const { data: sessaoAtual } = await supabase.auth.getSession();
  if (sessaoAtual.session) await afterPasswordStep();

  mfaForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    mfaErro.hidden = true;
    const dados = new FormData(mfaForm);
    const codigo = String(dados.get('codigo'));

    // listFactors consulta o servidor; se essa chamada falhar (rede, pagina
    // recarregada pela atualizacao do app), usa os fatores que vieram com a
    // propria sessao. A mensagem mostra o erro real em vez de "sem fator".
    const { data: factors, error: factorsError } = await supabase.auth.mfa.listFactors();
    let factorId = factors?.totp?.[0]?.id;
    if (!factorId) {
      const { data: sessao } = await supabase.auth.getSession();
      factorId = sessao.session?.user.factors?.find((f) => f.factor_type === 'totp' && f.status === 'verified')?.id;
    }
    if (!factorId) {
      mfaErro.textContent = factorsError
        ? `Não foi possível consultar o MFA (${factorsError.message}). Toque em "Entrar com outra conta" e entre de novo.`
        : 'Nenhum fator de MFA encontrado para esta conta.';
      mfaErro.hidden = false;
      return;
    }

    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId, code: codigo });
    if (error) {
      mfaErro.textContent = error.message;
      mfaErro.hidden = false;
      return;
    }

    navigate('/');
  });
}
