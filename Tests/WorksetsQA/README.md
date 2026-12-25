# Worksets · Рабочие наборы

The images show the native SwiftUI views in a test window with synthetic profiles. The search window uses a test model. The buttons dispatch selected IDs to a test handler. No remote sessions, credentials or Cloud accounts are needed for these previews.

Снимки показывают нативные представления SwiftUI на вымышленных профилях. Окно поиска использует тестовую модель. Кнопки передают выбранные идентификаторы тестовому обработчику. Снимки не подтверждают сетевое подключение.

| English · Light | Русский · Графит |
| --- | --- |
| ![Workset details](worksets-en.png) | ![Компактный список](worksets-ru.png) |
| ![Search by name](search-en.png) | ![Выбор набора в поиске](search-ru.png) |

## Acceptance

1. In an isolated workspace, create one RDP profile and one SSH profile. In Worksets, add RDP, SSH and SFTP and save. Open the set from Quick Connect with ⌘K, arrows and Return. No connection should start.
2. Star a set, duplicate it and rename the copy. Open Sort and choose Name, Favorites First and Manual directly. Check that the selection follows the same set. Escape must discard an edit. Reopen the workspace and verify the selection and order.
3. Rename a source profile and verify the new name. Delete it and create another profile with the old name. The original link must stay unavailable. Repair the set by removing the link and choosing an existing profile explicitly.
4. Use only approved test destinations. Start one connection at a time. Check that SFTP shows the requested pane in a narrow window. Delete a workset and verify the source profiles remain.

## Проверка

1. В изолированной среде создайте профиль RDP и профиль SSH. В «Рабочих наборах» выберите RDP, SSH и SFTP. Сохраните набор, найдите его через ⌘K и откройте стрелками и Return. Подключения не должны запускаться.
2. Отметьте набор звездой, создайте копию и переименуйте её. В меню сортировки выберите по очереди «По названию», «Сначала избранные» и «Вручную» без перехода в подменю. Выбранным должен оставаться тот же набор. Проверьте отмену правки через Escape. После перезапуска убедитесь, что выбор и порядок сохранились.
3. Переименуйте исходный профиль, проверьте новое имя, затем удалите профиль и создайте одноимённый. Старая ссылка должна остаться недоступной. Уберите её из набора и явно выберите замену.
4. На разрешённых тестовых хостах откройте по одному подключению. В узком окне SFTP должна открыться нужная панель. Удалите набор и убедитесь, что профили остались.
