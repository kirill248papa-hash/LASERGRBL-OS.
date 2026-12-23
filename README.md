# LASERGRBL OS

Linux-ОС для управления ЧПУ-станком (лазер) на базе GRBL.
Целевое железо: ПК с процессором Intel Core 2 Duo и 2 ГБ ОЗУ.

## Что умеет

- Загрузочная анимация "лазер вырезает название" (Plymouth).
- Автопоиск Arduino с GRBL по USB (udev -> /dev/grbl).
- Автозапуск GRBL-клиента (bCNC).
- Конвертер изображений в G-code: кидаешь картинку в ~/LaserJobs - станок гравирует.
- Всё оптимизировано под 2 ГБ ОЗУ: LXDE + zram.

## Сборка ISO

### Способ 1: GitHub Actions (рекомендую)

1. Fork/создай репозиторий и загрузи сюда: build-iso.sh, laseros-core2-duo.zip,
   папку .github/workflows/
2. Вкладка Actions -> "Build LASERGRBL OS ISO" -> Run workflow.
3. Через 15-25 минут скачай ISO из артефактов (Artifacts -> laseros-iso).
   Чтобы получить Release: поставь тег v1.0 (Releases -> Draft new release -> tag v1.0).

### Способ 2: локально (Linux/WSL)

    sudo bash build-iso.sh laseros-core2-duo.zip

Готовый файл: out/laseros-os-1.0-amd64.iso

## Установка на станочный ПК

1. Запиши ISO на флешку программой Rufus или Etcher.
2. Загрузись с флешки, поставь систему (или используй как live).
3. Вставь Arduino с прошивкой GRBL 1.1 - система найдёт её сама.
4. Кинь картинку в ~/LaserJobs - гравировка начнётся автоматически.

## Структура репозитория

    build-iso.sh                - скрипт сборки ISO
    laseros-core2-duo.zip       - все компоненты системы
    .github/workflows/build.yml - workflow для GitHub Actions

## Важно

- Первый тест гравировки делай на фанере при открытой крышке.
- Если монитор старый и экран чёрный - добавь nomodeset в GRUB_CMDLINE_LINUX_DEFAULT.
