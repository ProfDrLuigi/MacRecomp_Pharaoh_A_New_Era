#import "localization.h"

static NSString *activeLanguage = @"en";

void PharaohSelectHostLocale(NSString *localeIdentifier) {
    NSString *language = [NSLocale componentsFromLocaleIdentifier:localeIdentifier ?: @"en"][NSLocaleLanguageCode];
    NSArray *supported = @[@"en", @"de", @"fr", @"it", @"es"];
    activeLanguage = [supported containsObject:language ?: @""] ? language : @"en";
}

NSString *PharaohTranslate(NSString *german, NSString *english) {
    if ([activeLanguage isEqualToString:@"de"]) return german;
    if ([activeLanguage isEqualToString:@"en"]) return english;
    NSUInteger column = [@[@"fr", @"it", @"es"] indexOfObject:activeLanguage];
    if (column == NSNotFound) return english;
    // Columns are French, Italian and Spanish. English keys are shared by the
    // launcher and importer; German and English are the original source strings.
    static NSDictionary<NSString *, NSArray<NSString *> *> *translations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        translations = @{
            @"Game": @[@"Jeu", @"Gioco", @"Juego"],
            @"Mods": @[@"Mods", @"Mod", @"Mods"],
            @"Game files": @[@"Fichiers du jeu", @"File del gioco", @"Archivos del juego"],
            @"Display": @[@"Affichage", @"Schermo", @"Pantalla"],
            @"Quit": @[@"Quitter", @"Esci", @"Salir"],
            @"BepInEx is installed.": @[@"BepInEx est installé.", @"BepInEx è installato.", @"BepInEx está instalado."],
            @"Import BepInEx 5 to enable managed mods.": @[@"Importez BepInEx 5 pour activer les mods.", @"Importa BepInEx 5 per attivare le mod.", @"Importa BepInEx 5 para activar los mods."],
            @"Ready to play": @[@"Prêt à jouer", @"Pronto per giocare", @"Listo para jugar"],
            @"Import your original Steam installation of version 1.5.": @[@"Importez votre installation Steam originale de la version 1.5.", @"Importa l’installazione Steam originale della versione 1.5.", @"Importa tu instalación original de Steam de la versión 1.5."],
            @"Import game files…": @[@"Importer les fichiers…", @"Importa file di gioco…", @"Importar archivos…"],
            @"Open game folder": @[@"Ouvrir le dossier du jeu", @"Apri cartella del gioco", @"Abrir carpeta del juego"],
            @"Output resolution ": @[@"Résolution de sortie ", @"Risoluzione di uscita ", @"Resolución de salida "],
            @"Import Mods": @[@"Importer les mods", @"Importa mod", @"Importar mods"],
            @"Select the folder containing BepInEx and ModResources.": @[@"Sélectionnez le dossier contenant BepInEx et ModResources.", @"Seleziona la cartella contenente BepInEx e ModResources.", @"Selecciona la carpeta que contiene BepInEx y ModResources."],
            @"Play": @[@"Jouer", @"Gioca", @"Jugar"],
            @"Cancel": @[@"Annuler", @"Annulla", @"Cancelar"],
            @"Game version ": @[@"Version du jeu ", @"Versione del gioco ", @"Versión del juego "],
            @"App version ": @[@"Version de l’app ", @"Versione dell’app ", @"Versión de la app "],
            @"Display mode": @[@"Mode d’affichage", @"Modalità di visualizzazione", @"Modo de pantalla"],
            @"Window": @[@"Fenêtre", @"Finestra", @"Ventana"],
            @"Fullscreen": @[@"Plein écran", @"Schermo intero", @"Pantalla completa"],
            @"Render resolution": @[@"Résolution de rendu", @"Risoluzione di rendering", @"Resolución de renderizado"],
            @"Off": @[@"Désactivé", @"Disattivato", @"Desactivado"],
            @"1.5 ×": @[@"1,5 ×", @"1,5 ×", @"1,5 ×"],
            @"Show Metal HUD": @[@"Afficher le HUD Metal", @"Mostra HUD Metal", @"Mostrar HUD Metal"],
            @"Enable BepInEx mods (experimental)": @[@"Activer les mods BepInEx (expérimental)", @"Attiva mod BepInEx (sperimentale)", @"Activar mods BepInEx (experimental)"],
            @"Import Mods…": @[@"Importer les mods…", @"Importa mod…", @"Importar mods…"],
            @"Open Mods Folder": @[@"Dossier des mods", @"Apri cartella mod", @"Abrir carpeta de mods"],
            @"Invalid graphics settings in pharaoh_config.json.": @[@"Paramètres graphiques non valides dans pharaoh_config.json.", @"Impostazioni grafiche non valide in pharaoh_config.json.", @"Ajustes gráficos no válidos en pharaoh_config.json."],
            @"The game is already running.": @[@"Le jeu est déjà en cours d’exécution.", @"Il gioco è già in esecuzione.", @"El juego ya se está ejecutando."],
            @"MetalFX output exceeds 16384 pixels.": @[@"La sortie MetalFX dépasse 16384 pixels.", @"L’uscita MetalFX supera 16384 pixel.", @"La salida de MetalFX supera los 16384 píxeles."],
            @"Could not save graphics settings.": @[@"Impossible d’enregistrer les paramètres graphiques.", @"Impossibile salvare le impostazioni grafiche.", @"No se pudieron guardar los ajustes gráficos."],
            @"Game data is missing.": @[@"Les données du jeu sont manquantes.", @"Mancano i dati del gioco.", @"Faltan los datos del juego."],
            @"Game files are missing.": @[@"Les fichiers du jeu sont manquants.", @"Mancano i file del gioco.", @"Faltan los archivos del juego."],
            @"Diagnostics path is too long.": @[@"Le chemin de diagnostic est trop long.", @"Il percorso di diagnostica è troppo lungo.", @"La ruta de diagnóstico es demasiado larga."],
            @"Missing or incorrect file: %@": @[@"Fichier manquant ou incorrect : %@", @"File mancante o non corretto: %@", @"Archivo ausente o incorrecto: %@"],
            @"File does not match the supported Steam version: %@": @[@"Le fichier ne correspond pas à la version Steam prise en charge : %@", @"Il file non corrisponde alla versione Steam supportata: %@", @"El archivo no coincide con la versión de Steam compatible: %@"],
            @"Import manifest is missing.": @[@"Le manifeste d’importation est manquant.", @"Manca il manifesto di importazione.", @"Falta el manifiesto de importación."],
            @"Missing file or symbolic link: %@": @[@"Fichier manquant ou lien symbolique : %@", @"File mancante o collegamento simbolico: %@", @"Archivo ausente o enlace simbólico: %@"],
            @"Compatibility patch is missing.": @[@"Le correctif de compatibilité est manquant.", @"Manca la patch di compatibilità.", @"Falta el parche de compatibilidad."],
            @"Could not apply the local compatibility patch.": @[@"Impossible d’appliquer le correctif de compatibilité local.", @"Impossibile applicare la patch di compatibilità locale.", @"No se pudo aplicar el parche de compatibilidad local."],
            @"An existing GameData folder is unmanaged. Move it out of the way before importing.": @[@"Le dossier GameData existant n’est pas géré par le lanceur. Déplacez-le avant l’importation.", @"La cartella GameData esistente non è gestita dal launcher. Spostala prima dell’importazione.", @"La carpeta GameData existente no está gestionada por el iniciador. Muévela antes de importar."],
            @"Import the game files first with --import.": @[@"Importez d’abord les fichiers du jeu avec --import.", @"Importa prima i file del gioco con --import.", @"Importa primero los archivos del juego con --import."],
            @"Import": @[@"Importer", @"Importa", @"Importar"],
            @"Select your Pharaoh A New Era Steam installation folder (version 1.5).": @[@"Sélectionnez le dossier d’installation Steam de Pharaoh A New Era (version 1.5).", @"Seleziona la cartella di installazione Steam di Pharaoh A New Era (versione 1.5).", @"Selecciona la carpeta de instalación de Steam de Pharaoh A New Era (versión 1.5)."],
            @"Importing game files": @[@"Importation des fichiers du jeu", @"Importazione dei file del gioco", @"Importando archivos del juego"],
            @"Verifying and copying game files…": @[@"Vérification et copie des fichiers du jeu…", @"Verifica e copia dei file del gioco…", @"Verificando y copiando archivos del juego…"],
            @"Symbolic link in mod package.": @[@"Lien symbolique dans le paquet de mods.", @"Collegamento simbolico nel pacchetto di mod.", @"Enlace simbólico en el paquete de mods."],
            @"Select a folder containing BepInEx 5 (BepInEx/core/BepInEx.dll).": @[@"Sélectionnez un dossier contenant BepInEx 5 (BepInEx/core/BepInEx.dll).", @"Seleziona una cartella contenente BepInEx 5 (BepInEx/core/BepInEx.dll).", @"Selecciona una carpeta que contenga BepInEx 5 (BepInEx/core/BepInEx.dll)."],
            @"Import BepInEx 5 and your mods first.": @[@"Importez d’abord BepInEx 5 et vos mods.", @"Importa prima BepInEx 5 e le tue mod.", @"Importa primero BepInEx 5 y tus mods."],
        };
    });
    return translations[english][column] ?: english;
}
