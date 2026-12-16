import type { HelpChapter } from '../../types';

const chapter: HelpChapter = {
  id: 'venue-chat',
  title: 'Chat del local',
  summary: 'Cómo entrar al chat de un local estando ahí, escribir, mandar fotos y notas de voz, y salir.',
  goal: 'Vas a entrar al chat del local donde estás, a usarlo con tranquilidad y a salir cuando quieras.',
  sections: [
    {
      id: 'enter-the-chat',
      title: 'Entrar al chat del local',
      blocks: [
        {
          type: 'p',
          text: 'El chat de un local es para la gente que está en el local en ese momento. Por eso la app comprueba tu ubicación al entrar: así nadie de afuera se une. Usa tu ubicación solo mientras la app está abierta.',
        },
        {
          type: 'image',
          src: '/help/users/venue-chat/entry-sheet-es.webp',
          alt: 'Hoja de entrada al chat del local: tu nombre en el local, la tarjeta Participar en juegos, los puntos de seguridad, las tres líneas sobre el botón Entrar al chat y Ahora no.',
          platform: 'ios',
          width: 780,
          height: 1696,
        },
        {
          type: 'steps',
          items: [
            'Elige el local. En **Mapa**, toca su pin y luego **Entrar al chat**. En **Cerca**, toca **Entrar** en su tarjeta. También puedes escanear con la cámara de tu teléfono el QR del local o de tu mesa, si lo tiene.',
            'Si la app te lo pide, inicia sesión. Con un QR verás **Vas a entrar a** y el nombre del local antes de iniciar sesión.',
            'Se abre la hoja de entrada del local. Sale cada vez que entras al chat desde fuera (Mapa, Cerca o un QR), aunque ya hayas estado antes. Arriba, **ES | EN** cambia el idioma de la hoja. Mira lo que te muestra: tu nombre, los juegos, los puntos de seguridad y las tres líneas de abajo (más abajo se explican).',
            'Toca **Entrar al chat**. Si no quieres entrar ahora, toca **Ahora no**.',
            'Permite la ubicación en el aviso de tu teléfono.',
            'Espera mientras la app muestra **Verificando tu ubicación…**. Si estás dentro del local, entras al chat.',
          ],
        },
        {
          type: 'p',
          text: 'Qué ves en la hoja de entrada:',
        },
        {
          type: 'list',
          items: [
            '**Te verán como**: el nombre con el que te ven en este local. Toca **Cambiar** para elegir tu nombre, tu usuario o un apodo.',
            '**Mostrar mi mesa**: aparece solo si entraste con el QR de una mesa. Si lo dejas activado, quienes están en el local ven en qué mesa estás. Puedes cambiarlo cuando quieras en **Privacidad**.',
            '**Participar en juegos**: «Match y Verdad o Reto en este local. Cámbialo cuando quieras en Ajustes.» Aparece solo si el local tiene juegos.',
            'Los puntos de seguridad: solo te ven quienes están en el local, solo mayores de 18, Match se borra al salir, y puedes bloquear o reportar a cualquiera.',
            'Tres líneas fijas sobre el botón: «Al entrar aceptas nuestros Términos y Privacidad», «Usamos tu ubicación solo para confirmar que estás en el local. No guardamos tu ubicación exacta.» y «Los mensajes se borran a las 24 horas (salvo fijados o reportados).»',
          ],
        },
        {
          type: 'note',
          kind: 'important',
          text: 'Si no estás dentro del local, la app te dice a qué distancia estás y no te deja entrar. Acércate y toca **Reintentar**. Mientras tanto puedes tocar **Ver menú** para ver el menú.',
        },
        {
          type: 'note',
          kind: 'tip',
          text: 'Si negaste la ubicación, toca **Permitir ubicación**. Si el teléfono ya no deja preguntar, el botón es **Abrir Ajustes**: activa la ubicación para JChat y vuelve; la app lo intenta de nuevo.',
        },
      ],
    },
    {
      id: 'send-messages',
      title: 'Escribir, fotos y notas de voz',
      blocks: [
        { type: 'p', text: 'Para escribir un mensaje:' },
        {
          type: 'image',
          src: '/help/users/venue-chat/room-es.webp',
          alt: 'Sala de chat de un local, con la caja de mensaje, el botón de cámara y el de nota de voz.',
          platform: 'ios',
          width: 780,
          height: 1696,
        },
        {
          type: 'steps',
          items: [
            'Toca el campo **Mensaje…** y escribe.',
            'Toca el botón de enviar.',
          ],
        },
        { type: 'p', text: 'Para mandar una foto:' },
        {
          type: 'steps',
          items: [
            'Toca el botón de la cámara, junto al campo de mensaje.',
            'En **Enviar una foto**, elige **Cámara** para tomarla ahora o **Galería** para usar una que ya tienes.',
            'Si es la primera vez, permite el acceso a la cámara o a las fotos.',
          ],
        },
        { type: 'p', text: 'Para mandar una nota de voz:' },
        {
          type: 'steps',
          items: [
            'Con el campo de mensaje vacío, toca el botón del micrófono. Si es la primera vez, permite el micrófono.',
            'Habla. La app muestra el tiempo que llevas grabando.',
            'Toca el botón de enviar el mensaje de voz, o el de cancelar la grabación si no quieres mandarlo.',
          ],
        },
        {
          type: 'note',
          kind: 'important',
          text: 'Si tu mensaje tiene lenguaje que JChat no permite, la app muestra **Mensaje no enviado**. Reescríbelo con respeto. Si el local te silenció, verás **Estás silenciado** y no podrás escribir en esa sala.',
        },
      ],
    },
    {
      id: 'rooms-and-pins',
      title: 'Salas, mensajes fijados y ayuda del local',
      blocks: [
        {
          type: 'p',
          text: 'Arriba del chat ves cuántas personas hay en la sala y sus fotos. Si el local tiene más de una sala, aparecen como pestañas; toca una para cambiar de sala.',
        },
        {
          type: 'list',
          items: [
            'Una pestaña con candado es una sala protegida con contraseña. Al tocarla, escribe la **Contraseña de la sala** y toca **Entrar a la sala**. Si fallas varias veces, la app te pide esperar un rato.',
            'Cuando el local fija un mensaje, aparece en una franja arriba del chat. Tócala para ver todos los **Mensajes fijados**.',
            'El botón **+** de la barra de abajo abre un panel con **Foto**, **Menú** y **Servicio**.',
            'La campana abre tus notificaciones.',
          ],
        },
        { type: 'p', text: 'Para llamar al mesero o pedir ayuda al local:' },
        {
          type: 'steps',
          items: [
            'Toca el botón **+** y luego **Servicio**. También puedes tocar los tres puntos de arriba y elegir **Pedir ayuda al local**.',
            'Si quieres, escribe tu mesa o ubicación y una nota para el mesero.',
            'Toca **Llamar al mesero**.',
          ],
        },
        {
          type: 'note',
          kind: 'tip',
          text: 'Si ya llamaste hace poco, la app te pide esperar unos minutos antes de volver a llamar. Para pedir comida o bebida, mira [Pedir y pagar](/help/users/order-and-pay).',
        },
      ],
    },
    {
      id: 'people-and-safety',
      title: 'Otras personas, reportar y bloquear',
      blocks: [
        {
          type: 'steps',
          items: [
            'Toca la foto de alguien, arriba o junto a su mensaje. Se abre una tarjeta con **Perfil**, **DM**, **Seguir**, **Reportar** y **Bloquear**.',
            'Para actuar sobre un mensaje en concreto, mantén presionado el mensaje de otra persona y elige **Reportar mensaje** o **Bloquear a** esa persona.',
            'Si reportas, elige un motivo y toca **Enviar reporte**.',
          ],
        },
        {
          type: 'p',
          text: 'Al bloquear a alguien dejas de ver sus mensajes. Para ver los motivos de reporte y qué pasa después, mira [Seguridad](/help/users/safety#reporting). Para escribir a alguien en privado, mira [Mensajes](/help/users/messages).',
        },
      ],
    },
    {
      id: 'messages-expire',
      title: 'Los mensajes se borran a las 24 horas',
      blocks: [
        {
          type: 'p',
          text: 'Los mensajes del chat del local se borran 24 horas después de enviarse. Esto vale para los tuyos y para los de los demás. La hoja de entrada te lo dice: «Los mensajes se borran a las 24 horas (salvo fijados o reportados).» En la hoja de **Más opciones** también ves un recordatorio de esta regla.',
        },
        {
          type: 'image',
          src: '/help/users/venue-chat/room-more-es.webp',
          alt: 'Menú de la sala con Mi perfil, Mi cuenta y pedidos, Pedir ayuda al local y Salir del local, y el recordatorio de las 24 horas.',
          platform: 'ios',
          width: 780,
          height: 1696,
        },
        {
          type: 'list',
          items: [
            'El borrado se hace cada pocos minutos, así que un mensaje puede verse un rato más de lo esperado.',
            'Un mensaje fijado por el local se conserva mientras siga fijado.',
            'Las fotos y las notas de voz que enviaste a la sala se borran junto con su mensaje.',
            'Un mensaje que esté en revisión por un reporte se conserva hasta que se resuelve el reporte, con su foto si la tiene. Si el reporte es de seguridad infantil o de contenido sexual, o se envió a las autoridades, se conserva hasta un año después (salvo que al revisarlo resulte ser un desnudo de una persona adulta sin otra infracción).',
          ],
        },
        {
          type: 'note',
          kind: 'important',
          text: 'Esta regla es solo para el chat del local. Los mensajes directos son otra cosa: se explican en [Mensajes](/help/users/messages). Los plazos de conservación están en la [Política de Privacidad](/privacy#data-retention).',
        },
      ],
    },
    {
      id: 'leave',
      title: 'Salir del local',
      blocks: [
        {
          type: 'steps',
          items: [
            'En el chat, toca el botón de los tres puntos (**Más opciones**).',
            'Toca **Salir del local**.',
            'La app pregunta si quieres salir. Toca **Salir del local** para confirmar o **Cancelar** para quedarte.',
          ],
        },
        {
          type: 'image',
          src: '/help/users/venue-chat/leave-es.webp',
          alt: 'Aviso al salir del local, que explica que se pierde la conversación y lo que hiciste en Match.',
          platform: 'ios',
          width: 780,
          height: 1696,
        },
        {
          type: 'p',
          text: 'La flecha de volver solo te saca de la pantalla: sigues en el local. Desde las otras pestañas verás una barra con **Volver al chat** y **Salir**.',
        },
        {
          type: 'note',
          kind: 'important',
          text: 'Al salir se pierde la conversación del local. Para volver tienes que escanear el QR del local o estar dentro de él.',
        },
        {
          type: 'p',
          text: 'Mientras tienes el chat abierto, la app vuelve a comprobar de vez en cuando que sigues en el local. Si te vas del local, puede sacarte del chat y avisarte de que estás fuera del área del local. No sigue tu ubicación con la app cerrada.',
        },
      ],
    },
  ],
};

export default chapter;
