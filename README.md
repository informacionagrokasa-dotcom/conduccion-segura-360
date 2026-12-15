# Conducción Segura 360 · Multiárea

Evaluación preventiva de conductores (fatiga, reacción y atención) para varias áreas
(Seguridad, GAG, GIM, Tópico, Otros…), **grabada en video de principio a fin** en lugar de la selfie.

## Flujo del conductor
1. **Área**: elige su área o departamento.
2. **Datos**: conductor, placa y recorrido (listas propias de cada área).
3. **Activar cámara y comenzar**: desde ese momento se graba continuamente.
4. Preguntas → Prueba de reacción → Prueba de atención → Declaración y firma.
5. Al firmar se cierra la grabación y se muestra el resultado.

Durante la grabación:
- En la cabecera hay un indicador **REC** con la cámara en miniatura y el tiempo (tócalo para agrandar la vista).
- El video lleva una **marca de agua** con área, código, fecha/hora y el paso actual.
- Si la cámara se corta, aparece una pantalla que obliga a **reactivarla**; el video sigue siendo uno solo.
- Si el rostro no se ve (cámara tapada u oscura) se avisa al conductor y se cuentan los segundos.
- Cortes de cámara, rostro no visible y salidas de la app generan **alertas** para el supervisor.
- Si el celular no puede grabar video (navegadores muy antiguos), se guardan capturas cada 15 s.

## Panel del supervisor
- Resumen del día y **contadores por área** (toca un área para filtrar).
- Filtros por área, estado, fecha y búsqueda.
- Detalle con **reproductor de video y capítulos** (Preguntas, Reacción, Atención, Firma) y fotogramas de cada paso.
- Editor de **áreas, conductores, placas y recorridos** (agregar/quitar áreas sin tocar el código).
- Calidad de video (≈1–3 MB por minuto) y opción de grabar audio.
- Un supervisor por área (Seguridad, GAG, GIM, Tópico, Otros): solo ve las evaluaciones de su área y no puede cambiar la configuración. El usuario SUPERVISOR general ve todo y administra áreas, umbrales y PINs.

## Modos de funcionamiento
- **Solo dispositivo** (por defecto): registros en el navegador y videos en IndexedDB.
- **Con Supabase** (recomendado, varios celulares):
  1. Ejecuta `supabase-setup.sql` en el SQL Editor (puede ser el mismo proyecto de GAG 360; usa tablas `cs_…` y el bucket `cs-videos`).
  2. Pega `SUPABASE_URL` y `SUPABASE_ANON_KEY` al inicio del `<script>` de `index.html`.
  3. Los supervisores entran con su usuario y PIN (igual que sin Supabase); los PIN se guardan cifrados y se cambian desde el panel del supervisor general.
  4. Las evaluaciones se guardan primero en el celular y se suben (video incluido) cuando hay señal.

## Requisitos
- Publicar con **HTTPS** (por ejemplo GitHub Pages); la cámara no funciona en `http://`.
- Probado con Chrome/Android y navegadores de escritorio; iOS 14.3+ graba en MP4.

## Probar en local
```
python -m http.server 8765 --directory conduccion-segura-areas
```
y abrir http://localhost:8765 (localhost sí permite la cámara).
