$ ->
  $("div[data-max-values]:not(.survey-cards)").on "change", ":checkbox", ->
    max = Number($(@).data("max-values"))
    return if max <= 0
    condition = $(":checkbox:checked", @).length >= max
    $(":checkbox:not(:checked)", @).prop "disabled", condition
  $("div[data-max-values]:not(.survey-cards)").each (i, e) ->
    $(":checkbox", e).first().trigger("change")

  $("table.summable").each (i, table) ->
    table = $(table)
    row = $("tr:last", table).clone()
    row.find("th").html("Всего")

    table.recalc = ->
      row.find("td").each (j, td) ->
        td = $(td)
        val = 0
        $("tr", table).each (k, tr) ->
          v = Number $("td:eq(" + j + ")", $(tr)).find("input").val()
          val += v unless _(v).isNaN()
        td.html(val)

    table.on "blur input", =>
      table.recalc()

    table.recalc()
    table.append(row)

  $(".submit-survey").on "click", ->
    $button = $(@)
    $form = $button.parents("form:first")
    $form.prop "action", $button.data("action")
    true

  $(document).on "click", ".add-card", ->
    $button = $(@)
    $root = $("##{$button.data('cards')}")
    $container = $root.find(".cards-items")
    max = Number($root.data("max-values")) || 0
    current = $container.children(".card-item").length
    if max > 0 && current >= max
      return false
    $template = $("##{$button.data('template')}")
    html = $template[0].innerHTML.replace(/__INDEX__/g, "new_" + Date.now() + "_" + current)
    $container.append(html)
    updateConditions($container.closest("form"))
    false

  $(document).on "click", ".remove-card", ->
    $(@).closest(".card-item").remove()
    updateConditions($(@).closest("form"))
    false

  $(document).on "click", ".add-custom-value", ->
    $button = $(@)
    $container = $button.closest(".custom-values")
    name = $container.data("input-name")
    $row = $("<div class='custom-value-row'></div>")
    $row.append($("<input type='text' class='form-control' />").attr("name", name))
    $container.prepend($row)
    false

  $(document).on "click", ".remove-custom-value", ->
    $(@).closest(".custom-value-row").remove()
    false

  syncSelect = ($select) ->
    $input = $select.next(".allow-custom-input")
    return unless $input.length
    custom = $select.val() == "__custom__"
    $input.prop("disabled", !custom)
    if custom
      $select.prop("disabled", $input.val().length == 0 && $select.data("was-custom") != true)
    else
      $input.val("")
      $select.prop("disabled", false)

  $(".allow-custom-select").each (i, el) ->
    syncSelect($(el))

  $(document).on "change", ".allow-custom-select", ->
    $select = $(@)
    $input = $select.next(".allow-custom-input")
    if $select.val() == "__custom__"
      $input.prop("disabled", false).focus()
    else
      $input.val("").prop("disabled", true)
      $select.prop("disabled", false)

  $(document).on "input", ".allow-custom-select + .allow-custom-input", ->
    $input = $(@)
    $select = $input.prev(".allow-custom-select")
    if $input.val().length > 0
      $select.prop("disabled", true)
    else
      $select.prop("disabled", false)

  $(document).on "change", ".allow-custom-radio", ->
    $radio = $(@)
    $group = $radio.closest(".card-field, .form-group")
    $input = $group.find(".allow-custom-input")
    if $radio.val() == "__custom__"
      $input.prop("disabled", false).focus()
    else
      $input.val("").prop("disabled", true)
      $group.find(".allow-custom-radio").prop("disabled", false)

  $(document).on "input", ".allow-custom-input", ->
    $input = $(@)
    if $input.prev(".allow-custom-select").length
      return
    $group = $input.closest(".card-field, .form-group")
    $radios = $group.find(".allow-custom-radio")
    if $radios.length
      $radios.prop("disabled", $input.val().length > 0)

  fillCardFromEntry = ($card, entry, onlyEmpty = false) ->
    if entry.raw_bibtex
      $card.find(".card-raw-bibtex").val(entry.raw_bibtex)
    $.each entry.values, (fieldId, value) ->
      return if value == null || value == ""
      $inputs = $card.find('[name*="[values][' + fieldId + ']"]')
      $inputs.each (i, el) ->
        $el = $(el)
        if onlyEmpty && !$el.hasClass("doi-input") && $.trim(String($el.val() || "")).length > 0
          return
        if $el.is('[type=checkbox]')
          if onlyEmpty && $card.find('[name*="[values][' + fieldId + ']"]:checked').length > 0
            return
          $el.prop("checked", String($el.val()) == String(value) || _.isArray(value) && value.map(String).indexOf(String($el.val())) >= 0)
        else if $el.is('[type=radio]')
          if onlyEmpty && $card.find('[name*="[values][' + fieldId + ']"]:checked').length > 0
            return
          $el.prop("checked", String($el.val()) == String(value))
        else if $el.is('select')
          if onlyEmpty && $el.val() && String($el.val()).length > 0
            return
          found = false
          $el.find('option').each (j, option) ->
            if String($(option).val()) == String(value) || $(option).text().trim() == String(value)
              $el.val($(option).val())
              found = true
          if !found
            $el.append($('<option></option>').val(value).text(value))
            $el.val(value)
          $el.trigger("change")
        else if !$el.is('[type=file]')
          $el.val(value).trigger("input")

  $(document).on "click", ".doi-lookup-btn", ->
    $button = $(@)
    $card = $button.closest(".card-item")
    $cards = $card.closest(".survey-cards")
    url = $cards.data("doi-url")
    return false unless url
    $status = $button.closest(".card-field").find(".doi-status")
    doi = $.trim(String($card.find(".doi-input").val() || ""))
    if doi.length == 0
      $status.text($cards.data("msg-doi-empty"))
      return false
    $status.text($cards.data("msg-doi-loading"))
    $.ajax
      url: url
      type: "POST"
      data:
        field_id: $cards.data("field-id")
        doi: doi
    .done (data) ->
      values = data.values || {}
      fillCardFromEntry($card, { values: values }, true)
      updateConditions($card.closest("form"))
      provider = data.provider_name || data.provider || "DOI"
      $status.text(String($cards.data("msg-doi-loaded")).replace("%{provider}", provider))
    .fail (xhr) ->
      payload = xhr.responseJSON || {}
      code = payload.error
      if code == "rate_limited"
        provider = payload.provider_name || payload.provider || "DOI"
        message = String($cards.data("msg-doi-rate-limited")).replace("%{provider}", provider)
      else if code == "invalid_doi"
        message = $cards.data("msg-doi-invalid")
      else
        message = $cards.data("msg-doi-error")
      $status.text(message)
    false

  addCardFromTemplate = ($cards, entry) ->
    $container = $cards.find(".cards-items")
    max = Number($cards.data("max-values")) || 0
    current = $container.children(".card-item").length
    if max > 0 && current >= max
      return false
    $template = $cards.find("template")
    return false unless $template.length
    html = $template[0].innerHTML.replace(/__INDEX__/g, "new_" + Date.now() + "_" + Math.floor(Math.random() * 100000))
    $newCard = $(html)
    $container.append($newCard)
    fillCardFromEntry($newCard, entry)
    updateConditions($cards.closest("form"))
    true

  $(document).on "click", ".bibtex-import-btn", ->
    $button = $(@)
    $cards = $button.closest(".survey-cards")
    scope = $button.data("scope")
    $scopeEl = if scope == "block" then $button.closest(".bibtex-block-import") else $button.closest(".card-item")
    url = $cards.data("bibtex-url")
    return false unless url

    if scope == "item"
      $existingSelect = $scopeEl.find(".bibtex-entry-select")
      if $existingSelect.length
        entry = $scopeEl.data("bibtex-entries")[Number($existingSelect.val())]
        fillCardFromEntry($scopeEl, entry) if entry
        $existingSelect.remove()
        return false

    $file = $scopeEl.find(".bibtex-file")[0]
    $text = $scopeEl.find(".bibtex-text").val()
    formData = new FormData()
    formData.append("field_id", $cards.data("field-id"))
    formData.append("bibtex", $text) if $text
    if $file && $file.files && $file.files.length > 0
      formData.append("file", $file.files[0])

    $.ajax
      url: url
      type: "POST"
      data: formData
      processData: false
      contentType: false
    .done (data) ->
      entries = data.entries || []
      errors = data.errors || []
      if entries.length == 0
        message = if errors.length > 0 then $cards.data("msg-parse-error") else $cards.data("msg-no-entries")
        alert(message + (if errors.length > 0 then "\n" + errors.join("\n") else ""))
        return
      if scope == "block"
        max = Number($cards.data("max-values")) || 0
        available = if max > 0 then Math.max(0, max - $cards.find(".cards-items .card-item").length) else entries.length
        entries.slice(0, available).forEach (entry) ->
          addCardFromTemplate($cards, entry)
        if entries.length > available
          alert($cards.data("msg-too-many"))
      else
        if entries.length == 1
          fillCardFromEntry($scopeEl, entries[0])
        else
          $scopeEl.data("bibtex-entries", entries)
          $select = $("<select class='bibtex-entry-select form-control'></select>")
          entries.forEach (entry, index) ->
            $select.append($("<option></option>").val(index).text(entry.key || entry.entry_type))
          $select.on "change", ->
            selected = $scopeEl.data("bibtex-entries")[Number($(@).val())]
            fillCardFromEntry($scopeEl, selected) if selected
            $(@).remove()
          $target = $scopeEl.find(".bibtex-inline")
          $target = $scopeEl unless $target.length
          $target.prepend($select)
          alert($cards.data("msg-choose-entry"))
    .fail ->
      alert($cards.data("msg-parse-error"))
    false

  collectControlValues = ($wrapper) ->
    values = []
    $wrapper.find("input, select, textarea").filter ->
      !$(this).is(":disabled") && !$(this).is("[type=hidden]")
    .each ->
      $el = $(this)
      if $el.is("[type=checkbox], [type=radio]")
        if $el.is(":checked")
          values.push(String($el.val()))
          label = $.trim($el.closest("label").text())
          values.push(label) if label.length > 0
      else if $el.is("select")
        val = $el.val()
        values.push(String(val)) if val? && String(val).length > 0
        text = $.trim($el.find("option:selected").text())
        values.push(text) if text.length > 0
      else
        val = $el.val()
        values.push(String(val)) if val? && $.trim(String(val)).length > 0
    values

  conditionMatches = (condition, resolver) ->
    return true unless condition
    return true if $.isEmptyObject(condition)
    if condition.keys
      resolved = []
      for key in condition.keys
        resolved = resolved.concat(resolver(String(key)) || [])
      expected = condition.values
      expected = [expected] unless $.isArray(expected)
      expected = expected.map (v) -> String(v)
      if expected.length > 0 && expected[0].charAt(0) == "!"
        return resolved.indexOf(expected[0].slice(1)) < 0
      else
        return expected.some (v) -> resolved.indexOf(v) >= 0
    for key in Object.keys(condition)
      continue if key == "note"
      expected = condition[key]
      expected = [expected] unless $.isArray(expected)
      resolved = resolver(key) || []
      expected = expected.map (v) -> String(v)
      if expected.length > 0 && expected[0].charAt(0) == "!"
        return false if resolved.indexOf(expected[0].slice(1)) >= 0
      else
        return false unless expected.some (v) -> resolved.indexOf(v) >= 0
    true

  updateConditions = ($scope) ->
    $scope ||= $(document)
    $scope.find(".conditional-field").each ->
      $wrapper = $(@)
      condition = $wrapper.data("condition")
      condition = JSON.parse(condition) if typeof condition == "string" && condition.length > 0
      $card = $wrapper.closest(".card-item")
      active = if $card.length > 0
                 conditionMatches condition, (code) ->
                   target = $card.find(".card-field[data-child-code='" + code + "']").first()
                   collectControlValues(target)
               else
                 $form = $wrapper.closest("form")
                 conditionMatches condition, (code) ->
                   target = $form.find(".survey-field[data-field-code='" + code + "']").first()
                   collectControlValues(target)
      $wrapper.toggleClass("condition-inactive", !active)
      $controls = $wrapper.find("input, select, textarea").filter ->
        !$(this).is("[type=hidden]")
      $controls.prop("disabled", !active)
      conditional_required = $wrapper.attr("data-conditional-required") == "true"
      $wrapper.find(".conditional-star").toggle(active)
      if conditional_required
        $controls.filter("input[type=text], input[type=number], input[type=url], input[type=date], select, textarea").prop("required", active)
      $wrapper.find(".conditional-note").toggle(active)

  $("#survey-form").each ->
    updateConditions($(@))

  $(document).on "change input keyup", "#survey-form", ->
    updateConditions($(@))

  initStickySidebar = ->
    $sidebar = $(".survey-sidebar").first()
    return unless $sidebar.length
    $column = $sidebar.closest(".col-md-3, [class*='col-md-3']")
    return unless $column.length
    $container = $sidebar.closest(".survey-layout")
    $container = $column unless $container.length
    $container.css("position", "relative")
    positionSidebar = ->
      colOffset = $column.offset()
      containerOffset = $container.offset()
      containerHeight = $container.outerHeight()
      sidebarHeight = $sidebar.outerHeight()
      scrollTop = $(window).scrollTop()
      offset = 20
      if scrollTop + offset > colOffset.top
        if scrollTop + offset + sidebarHeight > containerOffset.top + containerHeight
          $sidebar.css
            position: "absolute"
            top: (containerHeight - sidebarHeight) + "px"
            left: ($column.offset().left - containerOffset.left) + "px"
            width: $column.width() + "px"
            maxHeight: ""
            overflowY: ""
            zIndex: ""
        else
          $sidebar.css
            position: "fixed"
            top: offset + "px"
            left: ($column.offset().left - $(window).scrollLeft()) + "px"
            width: $column.width() + "px"
            maxHeight: "calc(100vh - 40px)"
            overflowY: "auto"
            zIndex: 1000
      else
        $sidebar.css
          position: ""
          top: ""
          left: ""
          width: ""
          maxHeight: ""
          overflowY: ""
          zIndex: ""
    $(window).on "scroll resize", positionSidebar
    $(window).on "load", positionSidebar
    positionSidebar()
    setTimeout positionSidebar, 100

  initStickySidebar()
