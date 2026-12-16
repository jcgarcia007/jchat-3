/** Política de privacidad — Español. Página pública: sin var(--*), solo hex fijos. */

const LINK: React.CSSProperties = { color: "var(--color-brand-text-light)", textDecoration: "underline" };
const H2: React.CSSProperties = { fontSize: "18px", fontWeight: 700, marginTop: "36px", marginBottom: "10px", color: "var(--gray-900)" };
const P: React.CSSProperties = { lineHeight: "1.7", marginTop: "0", marginBottom: "14px", color: "var(--gray-700)" };
const UL: React.CSSProperties = { paddingLeft: "20px", lineHeight: "1.7", color: "var(--gray-700)", marginBottom: "14px" };

export function PrivacyES() {
  return (
    <>
      <h1 style={{ fontSize: "28px", fontWeight: 800, color: "var(--gray-900)", marginBottom: "6px", letterSpacing: "-0.5px" }}>
        Política de privacidad
      </h1>
      <p style={{ color: "var(--gray-500)", fontSize: "14px", marginTop: "0", marginBottom: "32px" }}>
        Última actualización: 15 de diciembre de 2026
      </p>

      <p style={P}>
        JChat es operado por <strong>Otunity Labs LLC</strong> ("Otunity Labs", "nosotros"), Florida, Estados Unidos. Esta política explica qué información
        recopilamos cuando usas la app móvil JChat, el sitio jchat.cloud, el panel de negocios (incluido
        dashboard.tabpos.cloud) y los servicios relacionados (en conjunto, el "Servicio"), cómo la usamos y
        qué opciones tienes.
      </p>

      {/* Tabla de contenido */}
      <nav
        aria-label="Contenido"
        style={{
          background: "var(--gray-100)",
          borderRadius: "10px",
          padding: "20px 24px",
          marginBottom: "40px",
          fontSize: "14px",
        }}
      >
        <p style={{ fontWeight: 700, marginTop: 0, marginBottom: "10px", color: "var(--gray-900)" }}>Contenido</p>
        <ol style={{ paddingLeft: "18px", margin: 0, lineHeight: "2" }}>
          <li><a href="#who-this-applies" style={LINK}>A quién aplica</a></li>
          <li><a href="#information-we-collect" style={LINK}>Información que recopilamos</a></li>
          <li><a href="#how-we-use" style={LINK}>Cómo usamos la información</a></li>
          <li><a href="#who-we-share" style={LINK}>Con quién compartimos la información</a></li>
          <li><a href="#your-content" style={LINK}>Tu contenido y otros usuarios</a></li>
          <li><a href="#data-retention" style={LINK}>Conservación</a></li>
          <li><a href="#delete-account" style={LINK}>Eliminar tu cuenta</a></li>
          <li><a href="#your-rights" style={LINK}>Tus derechos</a></li>
          <li><a href="#children" style={LINK}>Menores</a></li>
          <li><a href="#security" style={LINK}>Seguridad</a></li>
          <li><a href="#international" style={LINK}>Usuarios internacionales</a></li>
          <li><a href="#tracking" style={LINK}>Rastreo y publicidad</a></li>
          <li><a href="#changes" style={LINK}>Cambios</a></li>
          <li><a href="#contact" style={LINK}>Contacto</a></li>
        </ol>
      </nav>

      <h2 id="who-this-applies" style={H2}>1. A quién aplica</h2>
      <p style={P}>
        JChat tiene tres tipos de usuarios: <strong>miembros</strong> (personas que usan la app para ver
        lugares cercanos, chatear y pedir), <strong>dueños y personal de negocios</strong> (que administran
        un local con el panel y las herramientas de punto de venta) e <strong>invitados</strong> (personas
        que piden o pagan en un local escaneando un código QR sin crear cuenta). Esta política cubre a todos.
      </p>

      <h2 id="information-we-collect" style={H2}>2. Información que recopilamos</h2>
      <ul style={UL}>
        <li>
          <em>Cuenta:</em> correo, contraseña (guardada cifrada por nuestro proveedor de autenticación),
          nombre, usuario, foto de perfil, biografía, idioma y ajustes, y el <strong>año de nacimiento</strong> que
          nos das para confirmar que tienes 18 años o más (solo guardamos el año). Si inicias sesión con Apple o
          Google, recibimos el nombre y correo que esos servicios comparten.
        </li>
        <li>
          <em>Perfil de Match (opcional):</em> si usas Match, tu sexo (mujer, hombre o no binario), a quién quieres
          conocer (mujeres, hombres o todos), tus intereses y tus fotos. Es información sensible: se usa solo para
          mostrarte personas que encajan y mostrarte a ellas. Tus likes, matches y chats de Match se borran
          cuando sales del local (salvo con quienes te siguen mutuamente).
        </li>
        <li>
          <em>Ubicación precisa, solo mientras usas la app:</em> para mostrarte lugares cercanos, permitirte
          entrar al chat de un lugar o grupo cuando estás dentro de su radio, y conectar lectores de tarjeta
          cercanos. No recopilamos ubicación en segundo plano. Necesitamos tu ubicación para confirmar que
          estás dentro del local. Así nadie de afuera entra al chat. No guardamos tu ubicación exacta; solo
          confirmamos que estás aquí.
        </li>
        <li>
          <em>Contenido que creas:</em> mensajes de chat, mensajes directos, publicaciones, fotos,
          reseñas, notas de voz y cualquier otra cosa que compartas. Las fotos requieren permiso de cámara o
          galería; las notas de voz, de micrófono.
        </li>
        <li>
          <em>Pedidos y pagos:</em> artículos pedidos, importes, propinas y códigos de recibo.{" "}
          <strong>Nunca vemos ni guardamos tu número de tarjeta.</strong> Los pagos los procesa Stripe; solo
          recibimos la confirmación del pago, la marca de la tarjeta y sus últimos cuatro dígitos.
        </li>
        <li>
          <em>Pedidos de invitado:</em> si pides o pagas en un local por QR sin cuenta, guardamos un
          identificador aleatorio de dispositivo, una huella de dispositivo cifrada y una dirección IP
          cifrada, por seguridad y prevención de fraude (por ejemplo, para limitar pedidos abusivos). No se
          vinculan a tu nombre.
        </li>
        <li>
          <em>Datos de negocio:</em> si eres dueño o empleado, información de tu negocio, menú, empleados,
          mesas, ventas, inventario y tu cuenta de Stripe Connect.
        </li>
        <li>
          <em>Datos del dispositivo y diagnóstico:</em> tipo de dispositivo, sistema operativo, versión de
          la app, token de notificaciones push, registros de errores (vinculados solo a tu id de cuenta, nunca a tu nombre, correo ni IP).
        </li>
        <li>
          <em>Datos de seguridad:</em> reportes que envías, usuarios que bloqueas, acciones de moderación de
          los dueños de locales y resultados de verificación CAPTCHA.
        </li>
      </ul>

      <h2 id="how-we-use" style={H2}>3. Cómo usamos la información</h2>
      <p style={P}>
        Para prestar el Servicio (mapa, chat, pedidos, pagos, recibos, notificaciones); para mantenerlo
        seguro (prevención de fraude, límites de uso, moderación, bloqueo de dispositivos abusivos); para
        comunicarnos contigo sobre tu cuenta y pedidos; para mejorar el Servicio; y para cumplir la ley.
        Usamos la ubicación solo para las funciones descritas.
      </p>

      <h2 id="who-we-share" style={H2}>4. Con quién compartimos la información</h2>
      <p style={P}>
        No vendemos tu información personal. Solo la compartimos con proveedores que la procesan para
        nosotros bajo contrato y en la medida necesaria:
      </p>
      {/* BORRADOR PARA REVISIÓN LEGAL (A6, 2026-11): la lista de proveedores y los plazos de conservación de abajo son decisiones de Juan y NO los ha revisado un abogado. */}
      <ul style={UL}>
        <li><strong>Supabase</strong> — base de datos, autenticación y archivos, alojados en Estados Unidos.</li>
        <li><strong>Stripe</strong> — procesamiento de pagos, pagos a negocios y lectores de tarjeta. Nunca vemos ni guardamos el número de tu tarjeta.</li>
        <li><strong>Google Cloud Vision</strong> — revisión de seguridad de las fotos que envías en Match y en mensajes directos: los bytes de la foto se envían a Google para detectar contenido que incumple nuestras reglas.</li>
        <li><strong>Google Maps</strong> y <strong>Firebase Cloud Messaging</strong> (Google) — mapas en Android y notificaciones push. <strong>Apple</strong> — notificaciones push y Apple Maps en iOS.</li>
        <li><strong>Expo</strong> — notificaciones push (el título y el texto de una notificación pasan por el servicio push de Expo antes de llegar a tu teléfono) y compilación y actualizaciones de la app.</li>
        <li><strong>Sentry</strong> — diagnósticos técnicos (informes de errores y cierres inesperados), vinculados solo a tu id de cuenta, sin tu nombre, correo ni dirección IP.</li>
        <li><strong>hCaptcha</strong> — protección contra bots al iniciar sesión, registrarte o recuperar la contraseña.</li>
        <li><strong>Have I Been Pwned</strong> — al crear tu cuenta comprobamos si tu contraseña ha aparecido en una filtración de datos conocida. Solo se envían los 5 primeros caracteres del hash SHA-1 de la contraseña (k-anonimato), junto con tu dirección IP como en cualquier petición web, y solo al registrarte. Tu contraseña y el resto del hash nunca salen de tu dispositivo.</li>
        <li><strong>Resend</strong> — envío de correos de la cuenta (confirmación de registro, recuperación de contraseña, recibos).</li>
        <li><strong>Vercel</strong> — alojamiento web.</li>
      </ul>
      <p style={P}>
        Los dueños que usan el
        asistente de menús con IA envían su propio contenido de menú a un proveedor de IA (Anthropic /
        Claude); no se envían datos de miembros. Cuando pides en un local, el local recibe los detalles de
        tu pedido (y, en reservas, el nombre y contacto que indiques). También podemos divulgar información
        si la ley lo exige o para proteger los derechos y la seguridad de los usuarios y del Servicio.
      </p>

      <h2 id="your-content" style={H2}>5. Tu contenido y otros usuarios</h2>
      <p style={P}>
        Los mensajes que publicas en el chat de un lugar o grupo son visibles para las demás personas de ese
        chat. Tu perfil público (usuario, nombre, foto, biografía) es visible para otros miembros. Los
        dueños pueden moderar sus propios chats (silenciar, expulsar, bloquear). Puedes reportar o bloquear
        a cualquier persona desde su perfil.
      </p>
      <p style={P}>
        Si entras al chat de un local con el QR de una mesa, las personas de ese chat pueden ver en qué mesa
        estás; puedes apagarlo en la pantalla de entrada o en Privacidad. Mientras tienes abierto el chat de
        una mesa, los demás pueden ver que estás de paso en él. En cada local eliges cómo te ven: tu nombre,
        tu usuario o un apodo para ese local. El apodo no es anónimo: quien abra tu perfil ve tu usuario, y
        el dueño y el personal del local pueden ver tu usuario.
      </p>

      <h2 id="data-retention" style={H2}>6. Conservación</h2>
      <p style={P}>
        <strong>Mensajes del chat de un local.</strong> Los mensajes del chat de un local, con sus fotos y notas de voz, se borran
        automáticamente a las 24 horas. Se conservan más tiempo solo los mensajes que el local ha fijado, mientras sigan fijados, y
        los que están en revisión por un reporte: hasta que se resuelve y, si el reporte es de seguridad infantil o de contenido
        sexual, o se envió a las autoridades, hasta un año después (salvo que al revisarlo resulte ser un desnudo de una persona
        adulta sin otra infracción).
      </p>
      <p style={P}>
        <strong>Mensajes directos.</strong> Los mensajes directos entre dos personas no se borran automáticamente. Puedes eliminar
        una conversación de tu bandeja, pero eso solo la oculta para ti: la otra persona la sigue viendo. Una conversación se
        borra para las dos personas cuando cualquiera de las dos elimina su cuenta.
      </p>
      <p style={P}>
        <strong>Match y sus chats.</strong> Lo que haces en Match dentro de un local (likes, matches y sus chats) se borra poco
        después de que sales del local o dejas Match. Se conserva el chat con una persona solo si ustedes dos se siguen mutuamente,
        mientras haya una solicitud de seguimiento pendiente entre ambos o si, al momento de borrarlo, un mensaje está retenido por un
        reporte (en revisión o, si es de seguridad infantil o de contenido sexual o se envió a las autoridades, hasta un año después de
        resolverse). En ese último caso el chat puede quedar guardado hasta que una de las dos personas elimine su cuenta.
      </p>
      <p style={P}>
        <strong>Perfil y fotos de Match.</strong> Tu perfil de Match y sus fotos se conservan mientras tu cuenta esté activa, para
        que no tengas que crearlos en cada local. Puedes borrar tus fotos en cualquier momento desde Ajustes → Mi perfil de Match,
        y todo se borra al eliminar tu cuenta.
      </p>
      <p style={P}>
        Conservamos tu información mientras tu cuenta esté activa. Cuando eliminas tu cuenta borramos{" "}
        <strong>al momento</strong> tu perfil, fotos, mensajes, perfil de Match y publicaciones. Algunos
        registros se conservan después, durante estos plazos:
      </p>
      <p style={P}>
        <strong>Copias del contenido reportado.</strong> Cuando alguien reporta un contenido, guardamos en ese momento una copia
        privada del archivo reportado, aunque luego se borre el original. Si nuestro filtro automático o nuestro equipo rechazan
        una foto por contenido sexual explícito, no se muestra a otras personas, se crea un reporte para nuestro equipo y guardamos una
        copia privada con él. Si al revisarla resulta ser un desnudo de una persona adulta sin otra infracción, borramos esa copia 7 días
        después. Las demás copias duran lo mismo que su reporte.
      </p>
      <ul style={UL}>
        <li><strong>Pedidos y pagos:</strong> 7 años, sin tus datos personales, por obligaciones fiscales y contables.</li>
        <li><strong>Registros de seguridad:</strong> 90 días. El registro de acciones de moderación y de suspensiones de cuentas: 1 año.</li>
        <li><strong>Reportes cerrados</strong> (con la evidencia que llevan, incluidas copias del contenido reportado): 1 año desde que se resuelven. Reportes de seguridad infantil o de contenido sexual, o enviados a las autoridades (NCMEC): 2 años desde que se resuelven, salvo los que se resuelvan como desnudo de una persona adulta sin otra infracción. Los reportes abiertos se conservan hasta que se resuelven.</li>
        <li><strong>Registros de moderación</strong> de chats y juegos de los locales, y <strong>registros de reservas de mesa</strong>: 1 año.</li>
        <li><strong>Registros del escaneo de fotos</strong> y <strong>registros de entrega de correos</strong>: 90 días (30 días los correos entregados).</li>
        <li><strong>Regalos</strong> que enviaste o recibiste: se conservan sin tu identidad.</li>
      </ul>
      <p style={P}>
        Los identificadores de pedidos de invitados se conservan un tiempo limitado por seguridad.
      </p>
      <p style={P}>
        Cuando eliminas tu cuenta, los reportes que hiciste o recibiste se conservan <strong>desvinculados de tu cuenta</strong> hasta que termine
        su plazo de arriba. La evidencia que contienen (por ejemplo el texto o la foto reportados, o el nombre que tenía el perfil) se
        conserva tal como era. Si tu cuenta estaba suspendida por una infracción confirmada, guardamos una huella cifrada de tu correo
        (no el correo) hasta 2 años para impedir que se abran cuentas nuevas. Para apelar, escribe a{" "}
        <a href="mailto:soporte@jchat.cloud" style={LINK}>soporte@jchat.cloud</a>.
      </p>

      <h2 id="delete-account" style={H2}>7. Eliminar tu cuenta</h2>
      <p style={P}>
        Puedes eliminar tu cuenta de forma permanente en cualquier momento desde la app:{" "}
        <strong>Ajustes → Eliminar cuenta</strong>, o en la web en{" "}
        <a href="/account/delete" style={LINK}>jchat.cloud/account/delete</a>. La eliminación es inmediata e irreversible. Si no puedes
        acceder a la app, escríbenos a{" "}
        <a href="mailto:soporte@jchat.cloud" style={LINK}>soporte@jchat.cloud</a> desde el correo
        de tu cuenta y la eliminaremos.
      </p>
      <p style={P}>
        <strong>Cuentas de dueños de locales.</strong> Puedes eliminar tu cuenta tú mismo desde la app (Ajustes → Eliminar
        cuenta) o en jchat.cloud/account/delete. Tu local se cierra (deja de ser visible y de aceptar pedidos) y tus datos
        personales se borran de inmediato. Los registros de pedidos, pagos y recibos del local se conservan hasta 7 años,
        sin tus datos personales, porque la contabilidad y la normativa fiscal lo exigen. Tu suscripción se cancela al
        momento, sin reembolso del periodo ya pagado. Si Stripe aún tiene saldo tuyo sin transferir, primero debe llegar a
        tu banco.
      </p>

      <h2 id="your-rights" style={H2}>8. Tus derechos</h2>
      <p style={P}>
        Según dónde vivas, puedes tener derecho a acceder, corregir, descargar o eliminar tu información
        personal, y a oponerte o limitar ciertos tratamientos. Puedes editar tu perfil y ajustes en la app y
        contactarnos para lo demás. No te discriminaremos por ejercer tus derechos.
      </p>

      <h2 id="children" style={H2}>9. Menores</h2>
      <p style={P}>
        JChat es para adultos. Debes tener <strong>18 años o más</strong> para crear una cuenta. No
        recopilamos a sabiendas información de menores de 18; si crees que lo hemos hecho, contáctanos y la
        eliminaremos.
      </p>

      <h2 id="security" style={H2}>10. Seguridad</h2>
      <p style={P}>
        Los datos se cifran en tránsito (HTTPS/TLS). El acceso a datos personales está restringido y las
        operaciones sensibles (pagos, eliminación de cuenta, moderación) se ejecutan en nuestros servidores,
        no en tu dispositivo. Ningún sistema es totalmente seguro; usa una contraseña fuerte y activa el
        bloqueo biométrico opcional en Ajustes.
      </p>

      <h2 id="international" style={H2}>11. Usuarios internacionales</h2>
      <p style={P}>
        Nuestros servidores están en Estados Unidos. Si usas el Servicio desde otro país, tu información se
        transfiere y procesa en Estados Unidos.
      </p>

      <h2 id="tracking" style={H2}>12. Rastreo y publicidad</h2>
      <p style={P}>
        No usamos tus datos para publicidad de terceros ni te rastreamos en apps o sitios de otras empresas.
      </p>

      <h2 id="changes" style={H2}>13. Cambios</h2>
      <p style={P}>
        Podemos actualizar esta política. Publicaremos la nueva versión aquí con su fecha y, si el cambio es
        importante, te avisaremos en la app.
      </p>

      <h2 id="contact" style={H2}>14. Contacto</h2>
      <p style={P}>
        Otunity Labs LLC · Florida, EE. UU. ·{" "}
        <a href="mailto:soporte@jchat.cloud" style={LINK}>soporte@jchat.cloud</a>
      </p>
    </>
  );
}
