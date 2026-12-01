import { Injectable } from '@angular/core';
import { jsPDF } from 'jspdf';
import ExcelJS from 'exceljs';

export interface ReportSection {
  name: string;
  description?: string;
  rows: Record<string, string | number>[];
}

@Injectable({ providedIn: 'root' })
export class ReportExportService {
  async exportPdf(title: string, subtitle: string, sections: ReportSection[]): Promise<void> {
    const pdf = new jsPDF({ orientation: 'landscape', unit: 'mm', format: 'a4' });
    const logo = await this.loadImage('/assets/img/logo_splash.png');
    const rainbow = await this.loadImage('/assets/img/img8.jpg');
    const footer = await this.loadImage('/assets/img/img2.jpg');
    const margin = 14;
    const pageWidth = pdf.internal.pageSize.getWidth();
    const pageHeight = pdf.internal.pageSize.getHeight();
    let y = 0;

    const drawHeader = (page: number): number => {
      pdf.setFillColor(250, 248, 253);
      pdf.rect(0, 0, pageWidth, 37, 'F');
      if (logo) pdf.addImage(logo, 'PNG', margin, 5, 23, 23);
      if (rainbow) pdf.addImage(rainbow, 'JPEG', pageWidth - 56, 0, 56, 37);
      pdf.setTextColor(77, 82, 127);
      pdf.setFont('helvetica', 'bold');
      pdf.setFontSize(17);
      pdf.text('PathHome', margin + 27, 14);
      pdf.setFontSize(13);
      pdf.text(title, margin + 27, 22);
      pdf.setFont('helvetica', 'normal');
      pdf.setFontSize(8);
      pdf.setTextColor(115, 119, 151);
      pdf.text(subtitle, margin + 27, 29, { maxWidth: pageWidth - 95 });
      pdf.setDrawColor(226, 219, 241);
      pdf.line(margin, 37, pageWidth - margin, 37);
      pdf.setFontSize(8);
      pdf.text(`Generado ${new Intl.DateTimeFormat('es-DO', { dateStyle: 'medium', timeStyle: 'short' }).format(new Date())}`, margin, 43);
      pdf.text(`Página ${page}`, pageWidth - margin, 43, { align: 'right' });
      if (footer) pdf.addImage(footer, 'JPEG', pageWidth - 54, pageHeight - 18, 54, 18);
      return 51;
    };

    y = drawHeader(1);
    for (const section of sections) {
      if (y > pageHeight - 25) { pdf.addPage(); y = drawHeader(pdf.getNumberOfPages()); }
      pdf.setFont('helvetica', 'bold');
      pdf.setFontSize(12);
      pdf.setTextColor(92, 68, 170);
      pdf.text(section.name, margin, y);
      y += 7;
      const description = section.description ?? this.sectionDescription(section.name);
      if (description) {
        pdf.setFont('helvetica', 'normal'); pdf.setFontSize(8); pdf.setTextColor(115, 119, 151);
        const lines = pdf.splitTextToSize(description, pageWidth - margin * 2) as string[];
        pdf.text(lines, margin, y);
        y += lines.length * 4 + 2;
      }
      if (!section.rows.length) {
        pdf.setFont('helvetica', 'normal'); pdf.setFontSize(9); pdf.setTextColor(120, 124, 148);
        pdf.text('Sin registros para este período.', margin, y); y += 9; continue;
      }
      const headers = Object.keys(section.rows[0]);
      const usableWidth = pageWidth - margin * 2;
      const columnWidth = usableWidth / headers.length;
      const rowHeight = 8;
      pdf.setFillColor(112, 88, 207); pdf.rect(margin, y - 4, usableWidth, rowHeight, 'F');
      pdf.setFont('helvetica', 'bold'); pdf.setFontSize(7); pdf.setTextColor(255, 255, 255);
      headers.forEach((header, index) => pdf.text(header, margin + index * columnWidth + 2, y + 1, { maxWidth: columnWidth - 4 }));
      y += rowHeight;
      pdf.setFont('helvetica', 'normal'); pdf.setFontSize(7);
      for (const [rowIndex, row] of section.rows.entries()) {
        const values = headers.map((key) => String(row[key] ?? '—').replace(/\s+/g, ' '));
        const cells = values.map((value) => pdf.splitTextToSize(value, columnWidth - 4) as string[]);
        const lines = Math.max(1, ...cells.map((cell) => cell.length));
        const height = Math.max(rowHeight, lines * 3.5 + 3);
        if (y + height > pageHeight - 20) {
          pdf.addPage(); y = drawHeader(pdf.getNumberOfPages());
          pdf.setFillColor(112, 88, 207); pdf.rect(margin, y - 4, usableWidth, rowHeight, 'F');
          pdf.setFont('helvetica', 'bold'); pdf.setFontSize(7); pdf.setTextColor(255, 255, 255);
          headers.forEach((header, index) => pdf.text(header, margin + index * columnWidth + 2, y + 1, { maxWidth: columnWidth - 4 }));
          y += rowHeight; pdf.setFont('helvetica', 'normal'); pdf.setFontSize(7);
        }
        if (rowIndex % 2 === 0) { pdf.setFillColor(248, 246, 252); pdf.rect(margin, y - 4, usableWidth, height, 'F'); }
        pdf.setTextColor(70, 76, 112);
        cells.forEach((cell, index) => pdf.text(cell, margin + index * columnWidth + 2, y, { lineHeightFactor: 1.15, maxWidth: columnWidth - 4 }));
        y += height;
      }
      y += 7;
    }
    pdf.save(`PathHome-${this.fileSlug(title)}.pdf`);
  }

  async exportExcel(title: string, subtitle: string, sections: ReportSection[]): Promise<void> {
    const workbook = new ExcelJS.Workbook();
    workbook.creator = 'PathHome';
    workbook.title = title;
    workbook.subject = subtitle;
    workbook.created = new Date();
    workbook.modified = new Date();
    workbook.company = 'PathHome';
    const logo = await this.loadImage('/assets/img/logo_splash.png');
    const logoId = logo ? workbook.addImage({ base64: logo, extension: 'png' }) : null;
    const violet = '7357DC';
    const ink = '4D557F';
    const muted = '777E9F';
    const pale = 'F5F1FC';
    const borderColor = 'E6E1EF';
    const rainbowColors = ['F6A6C8', 'FFD18B', 'F8E58B', 'A9DEC7', 'A7C9F5', 'C3A7ED'];
    const generatedAt = new Intl.DateTimeFormat('es-DO', { dateStyle: 'long', timeStyle: 'short' }).format(new Date());
    const cover = workbook.addWorksheet('Resumen', { properties: { tabColor: { argb: violet } } });
    cover.columns = [{ width: 24 }, { width: 14 }, { width: 14 }, { width: 13 }, { width: 24 }, { width: 24 }, { width: 24 }];
    cover.mergeCells('A1:A2');
    cover.mergeCells('B1:G1');
    cover.mergeCells('B2:G2');
    if (logoId !== null) cover.addImage(logoId, 'A1:A2');
    cover.getCell('B1').value = 'PathHome';
    cover.getCell('B1').font = { name: 'Aptos Display', size: 23, bold: true, color: { argb: ink } };
    cover.getCell('B2').value = title;
    cover.getCell('B2').font = { name: 'Aptos', size: 13, color: { argb: muted } };
    cover.mergeCells('A3:G3');
    cover.getCell('A3').value = subtitle;
    cover.getCell('A3').font = { name: 'Aptos', size: 11, color: { argb: ink } };
    cover.getRow(3).height = 25;
    for (let i = 0; i < rainbowColors.length; i++) cover.getCell(4, i + 1).fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: rainbowColors[i] } };
    cover.getRow(4).height = 5;
    cover.mergeCells('A6:G6');
    cover.getCell('A6').value = `Generado: ${generatedAt}`;
    cover.getCell('A6').font = { name: 'Aptos', size: 10, color: { argb: muted }, italic: true };
    cover.mergeCells('A8:C8');
    cover.getCell('A8').value = 'CONTENIDO DEL REPORTE';
    cover.getCell('A8').font = { name: 'Aptos', size: 10, bold: true, color: { argb: 'FFFFFF' } };
    cover.getCell('A8').fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: violet } };
    cover.getCell('D8').value = 'REGISTROS'; cover.getCell('D8').font = { name: 'Aptos', size: 10, bold: true, color: { argb: 'FFFFFF' } }; cover.getCell('D8').fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: violet } };
    cover.mergeCells('E8:G8');
    cover.getCell('E8').value = 'QUÉ INFORMACIÓN INCLUYE'; cover.getCell('E8').font = { name: 'Aptos', size: 10, bold: true, color: { argb: 'FFFFFF' } }; cover.getCell('E8').fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: violet } };
    const descriptions: Record<string, string> = { Solicitudes: 'Personas y familias, tipo de solicitud y estado de revisión.', Documentos: 'Documentos recibidos, tipo de documento, archivo y fecha.', Citas: 'Familia o caso, tipo de cita, fecha, hora y asistencia.', Procesos: 'Familias, niños, etapa del proceso, estado y decisión.', Informes: 'Informes profesionales, fecha, estado, observaciones y recomendación.', 'Niños publicados': 'Niños disponibles actualmente en el catálogo de PathHome, con su institución, edad, intereses y características.', 'Niños de tus procesos': 'Niños que aparecen en los procesos asignados o visibles para este perfil profesional.', 'Niños entregados a familias': 'Niños cuya entrega a una familia fue confirmada, con familia y fecha de entrega.' };
    sections.forEach((section, index) => {
      const row = cover.getRow(9 + index);
      row.getCell(1).value = section.name;
      row.getCell(4).value = section.rows.length;
      row.getCell(5).value = section.description ?? descriptions[section.name] ?? `Detalle de ${section.name.toLocaleLowerCase('es')}.`;
      cover.mergeCells(`A${row.number}:C${row.number}`);
      cover.mergeCells(`E${row.number}:G${row.number}`);
      row.height = 30;
      row.font = { name: 'Aptos', size: 10, color: { argb: ink } };
      row.getCell(1).font = { name: 'Aptos', size: 11, bold: true, color: { argb: violet } };
      row.getCell(4).font = { name: 'Aptos', size: 12, bold: true, color: { argb: ink } };
      row.getCell(5).alignment = { wrapText: true, vertical: 'middle' };
      for (let col = 1; col <= 7; col++) {
        row.getCell(col).border = { bottom: { style: 'thin', color: { argb: borderColor } } };
        if (index % 2 === 0) row.getCell(col).fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: pale } };
      }
    });
    cover.mergeCells(`A${10 + sections.length}:G${10 + sections.length}`);
    cover.getCell(`A${10 + sections.length}`).value = 'Cada pestaña incluye el detalle de los mismos registros que aparecen en el PDF. La información corresponde al alcance permitido para esta cuenta.';
    cover.getCell(`A${10 + sections.length}`).font = { name: 'Aptos', size: 9, color: { argb: muted }, italic: true };
    cover.getCell(`A${10 + sections.length}`).alignment = { wrapText: true, vertical: 'middle' };
    cover.getRow(10 + sections.length).height = 32;
    cover.views = [{ state: 'frozen', ySplit: 8 }];

    for (const section of sections) {
      const sheet = workbook.addWorksheet(section.name.slice(0, 31), { properties: { tabColor: { argb: violet } } });
      const headers = Object.keys(section.rows[0] ?? { Resultado: 'Sin registros' });
      sheet.columns = headers.map((header) => ({ header, key: header, width: Math.max(16, Math.min(38, header.length + 7)) }));
      const lastColumn = headers.length;
      const lastLetter = sheet.getColumn(lastColumn).letter;
      sheet.mergeCells(`A1:${lastLetter}1`);
      sheet.getCell('A1').value = `PathHome  |  ${section.name}`;
      sheet.getCell('A1').font = { name: 'Aptos Display', size: 18, bold: true, color: { argb: ink } };
      sheet.getRow(1).height = 31;
      sheet.mergeCells(`A2:${lastLetter}2`);
      sheet.getCell('A2').value = `${section.description ?? descriptions[section.name] ?? `Detalle de ${section.name.toLocaleLowerCase('es')}.`}  ·  ${section.rows.length} registros`;
      sheet.getCell('A2').font = { name: 'Aptos', size: 10, color: { argb: muted } };
      sheet.getCell('A2').alignment = { wrapText: true, vertical: 'middle' };
      sheet.getRow(2).height = 28;
      for (let col = 1; col <= Math.max(lastColumn, 6); col++) sheet.getCell(3, col).fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: rainbowColors[(col - 1) % rainbowColors.length] } };
      sheet.getRow(3).height = 5;
      sheet.mergeCells(`A4:${lastLetter}4`);
      sheet.getCell('A4').value = `Fecha de generación: ${generatedAt}`;
      sheet.getCell('A4').font = { name: 'Aptos', size: 9, color: { argb: muted }, italic: true };
      const headerRow = sheet.getRow(6);
      headerRow.values = headers;
      headerRow.height = 28;
      headerRow.eachCell((cell) => {
        cell.font = { name: 'Aptos', size: 10, bold: true, color: { argb: 'FFFFFF' } };
        cell.fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: violet } };
        cell.alignment = { vertical: 'middle', wrapText: true };
        cell.border = { bottom: { style: 'medium', color: { argb: '5940BE' } } };
      });
      const dataRows = section.rows.length ? section.rows : [{ Resultado: 'Sin registros para esta categoría.' }];
      dataRows.forEach((record, index) => {
        const row = sheet.addRow(headers.map((header) => record[header] ?? '—'));
        row.height = 24;
        row.eachCell((cell) => {
          cell.font = { name: 'Aptos', size: 10, color: { argb: ink } };
          cell.alignment = { vertical: 'middle', wrapText: true };
          cell.border = { bottom: { style: 'hair', color: { argb: borderColor } } };
          if (index % 2 === 0) cell.fill = { type: 'pattern', pattern: 'solid', fgColor: { argb: 'F8F6FC' } };
        });
      });
      sheet.autoFilter = { from: { row: 6, column: 1 }, to: { row: 6 + dataRows.length, column: lastColumn } };
      sheet.views = [{ state: 'frozen', ySplit: 6, xSplit: 0 }];
      sheet.pageSetup = { orientation: 'landscape', fitToPage: true, fitToWidth: 1, fitToHeight: 0, paperSize: 9, printTitlesRow: '1:6' };
      sheet.headerFooter.oddFooter = '&LPathHome · Reporte privado&CPage &P de &N';
      sheet.eachRow((row) => row.eachCell((cell) => { cell.protection = { locked: true }; }));
      if (logoId !== null) sheet.addImage(logoId, `${sheet.getColumn(lastColumn).letter}1:${sheet.getColumn(lastColumn).letter}2`);
    }

    const buffer = await workbook.xlsx.writeBuffer();
    const url = URL.createObjectURL(new Blob([buffer as BlobPart], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }));
    const link = document.createElement('a');
    link.href = url;
    link.download = `PathHome-${this.fileSlug(title)}.xlsx`;
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  private async loadImage(path: string): Promise<string | null> {
    try {
      const response = await fetch(path);
      if (!response.ok) return null;
      const blob = await response.blob();
      return await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => resolve(String(reader.result));
        reader.onerror = () => reject(reader.error);
        reader.readAsDataURL(blob);
      });
    } catch { return null; }
  }

  private fileSlug(value: string): string {
    return value.normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/gi, '-').replace(/^-|-$/g, '').toLowerCase();
  }

  private sectionDescription(name: string): string {
    const descriptions: Record<string, string> = {
      Solicitudes: 'Personas y familias, tipo de solicitud y estado de revisión.',
      Documentos: 'Documentos recibidos, tipo, archivo y fecha de envío.',
      Citas: 'Familia o caso, tipo de cita, fecha, hora y asistencia.',
      Procesos: 'Familias, niños, etapa del proceso, estado y decisión.',
      Informes: 'Informes profesionales, fecha, estado, observaciones y recomendación.',
      'Niños publicados': 'Niños disponibles actualmente en el catálogo de PathHome, con su institución, edad, intereses y características.',
      'Niños de tus procesos': 'Niños que aparecen en los procesos asignados o visibles para este perfil profesional.',
      'Niños entregados a familias': 'Niños cuya entrega a una familia fue confirmada, con familia y fecha de entrega.',
    };
    return descriptions[name] ?? '';
  }
}
