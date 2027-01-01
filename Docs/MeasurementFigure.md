# Measurement figure

The [original illustration](../HealthLogger/Assets.xcassets/MeasurementFigure.imageset/MeasurementFigure.png)
is a transparent 887 × 1774 pixel PNG created with the built-in Imagegen tool. The illustration contains no
measurement data. [MeasurementDiagram.swift](../HealthLogger/MeasurementDiagram.swift) draws the tape and
its tick marks, applies the close-ups and handles selection in the same image coordinates.

If you replace the figure, adjust each tape position and crop to the new artwork and run
`MeasurementDiagramTests` and `MeasurementDiagramUITests`. Check which side is highlighted on the front view.
The person's left appears on the viewer's right.

## Original prompt

Create a single original full-body adult mannequin illustration for the interactive body measurement guide of a polished iPhone fitness app. One centered figure, standing upright and facing exactly forward in an orthographic view from the crown of the head to both feet. Normal adult proportions, gender-neutral, healthy average build, natural unexaggerated shoulders, chest, waist and thighs. Relaxed straight arms held slightly out and away from the sides, about 15 degrees, so the arms are clearly separated from the torso and hands clear the hips. Feet facing front about hip width apart with visible space between the legs. Symmetrical. Minimal blank head with subtle ears, smooth neck, no hair or facial features. Fully clothed in a fitted, seamless, light cool gray-blue sleeveless athletic top and slightly deeper slate-blue fitted mid-thigh training shorts. Show natural body contours with a subtle collarbone and knee shapes and clear calves. Entire figure in a monochromatic pale blue-gray palette including the head, hands and bare feet, like a matte porcelain anatomical model. Contemporary premium health editorial illustration, clean contours, subtle soft sculpted gradient shading, understated fine slate edge lines for clarity at small sizes. Front light. Slim vertical portrait canvas. Fill the height with the complete figure including feet, with a small safe margin on all sides. True transparent background. Absolutely no text, lines pointing to the figure, tape, bands, letters, labels, symbols, dots, logos, rulers, accessories, floor or cast shadow. The app will draw each measuring tape separately.
